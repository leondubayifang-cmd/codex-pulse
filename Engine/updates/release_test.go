package updates

import (
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"
)

const testRepo = "https://github.com/leondubayifang-cmd/codex-pulse/releases"
const testLatest = "https://api.github.com/repos/leondubayifang-cmd/codex-pulse/releases/latest"

func fixtureAsset(name string, b []byte) asset {
	return asset{Name: name, URL: testRepo + "/download/v1.10.0/" + name, State: "uploaded", Digest: fmt.Sprintf("sha256:%x", sha256.Sum256(b)), Size: int64(len(b))}
}

func fixtureRelease(b []byte) (release, []byte) {
	a := fixtureAsset("Codex-Pulse-1.10.0-macOS-arm64.zip", b)
	sums := fmt.Appendf(nil, "%x  %s\n", sha256.Sum256(b), a.Name)
	return release{Tag: "v1.10.0", URL: testRepo + "/tag/v1.10.0", Notes: "release notes", Assets: []asset{a, fixtureAsset("SHA256SUMS.txt", sums)}}, sums
}

func TestRejectUnstableAndForeignReleases(t *testing.T) {
	for _, change := range []func(*release){
		func(r *release) { r.Prerelease = true },
		func(r *release) { r.Draft = true },
		func(r *release) { r.Tag += "‑beta" },
		func(r *release) { r.URL = "https://github.com/example/repo/releases/tag/v1.10.0" },
		func(r *release) { r.Assets[0].URL = "https://github.com.evil.invalid/file.zip" },
		func(r *release) { r.Assets[1].URL = strings.Replace(r.Assets[1].URL, "v1.10.0", "v1.11.0", 1) },
		func(r *release) { r.Assets[0].Digest = "" },
		func(r *release) { r.Assets[1].Digest = "sha256:invalid" },
		func(r *release) { r.Assets = append(r.Assets, r.Assets[0]) },
		func(r *release) { r.Assets = r.Assets[:1] },
		func(r *release) { r.Assets[0].Size = 1024 * 1024 * 1024 },
	} {
		r, _ := fixtureRelease([]byte("payload"))
		change(&r)
		if _, code := r.candidate("darwin", "arm64"); code == "" {
			t.Fatalf("accepted %#v", r)
		}
	}
}

func TestStableVersionAndArchitecture(t *testing.T) {
	for _, v := range []string{"1.09.1", "v1.9.2", "1.2", "1.2.3.4", "1.9.-1", "1.9.1-rc.1", "10000000000000000.1.0", "1.9.+1"} {
		if _, ok := stable(v); ok {
			t.Errorf("accepted %s", v)
		}
	}
	for _, v := range []string{"1.9.1", "1.8.99", "0.99.99"} {
		if newer(v) {
			t.Errorf("accepted outdated version %s", v)
		}
	}
	for _, tc := range []struct{ os, arch, suffix string }{
		{"darwin", "arm64", "macOS-arm64.zip"}, {"darwin", "amd64", "macOS-x64.zip"}, {"windows", "amd64", "Windows-x64.zip"},
	} {
		r, _ := fixtureRelease([]byte("payload"))
		r.Assets[0] = fixtureAsset("Codex-Pulse-1.10.0-"+tc.suffix, []byte("payload"))
		c, code := r.candidate(tc.os, tc.arch)
		if code != "" || c.version != "1.10.0" || c.archive != r.Assets[0] || c.sums != r.Assets[1] {
			t.Errorf("%+v: %+v %s", tc, c, code)
		}
	}
	r, _ := fixtureRelease([]byte("payload"))
	for _, arch := range []string{"amd64", "386"} {
		if _, code := r.candidate("darwin", arch); code != "unsupported" {
			t.Errorf("wrong platform accepted: %s", code)
		}
	}
}

type transport func(*http.Request) (*http.Response, error)

func (f transport) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }
func clientFor(get func(string) []byte) *http.Client {
	return &http.Client{Transport: transport(func(req *http.Request) (*http.Response, error) {
		if req.Method != "GET" || req.Body != nil || req.URL.User != nil || req.Header.Get("Authorization") != "" || req.Header.Get("Cookie") != "" {
			return nil, fmt.Errorf("unexpected request")
		}
		b := get(req.URL.String())
		code := 200
		if b == nil {
			code = 404
		}
		return &http.Response{StatusCode: code, Body: io.NopCloser(bytes.NewReader(b))}, nil
	})}
}

func TestRedirectFilter(t *testing.T) {
	req := func(s string) *http.Request {
		u, err := url.Parse(s)
		if err != nil {
			t.Fatal(err)
		}
		return &http.Request{URL: u}
	}
	via := []*http.Request{req(testRepo + "/download/v1.10.0/SHA256SUMS.txt")}
	if err := redirect(req("https://release-assets.githubusercontent.com/github-production-release-asset/123/file?token=xyz"), via); err != nil {
		t.Fatal(err)
	}
	for _, s := range []string{"http://release-assets.githubusercontent.com/file", "https://release-assets.githubusercontent.com.evil.test/file", "https://evil.test@release-assets.githubusercontent.com/file", "https://github.com/another/repo", "https://release-assets.githubusercontent.com:443/file"} {
		if err := redirect(req(s), via); err == nil {
			t.Errorf("allowed %s", s)
		}
	}
	if err := redirect(req("https://release-assets.githubusercontent.com/file"), []*http.Request{req(testLatest)}); err == nil {
		t.Fatal("API redirected")
	}
}

func TestDownloadRequiresManifestAndBothDigests(t *testing.T) {
	original := []byte("original payload")
	r, sums := fixtureRelease(original)
	raw, err := json.Marshal(r)
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name           string
		body, manifest []byte
		repin          bool
		want           string
	}{
		{"match", original, sums, false, ""},
		{"archive", []byte("Original payload"), sums, false, "verify"},
		{"manifest tampered", original, bytes.ReplaceAll(sums, []byte("  "), []byte(" *")), false, "verify"},
		{"wrong filename", original, bytes.ReplaceAll(sums, []byte("arm64"), []byte("x64")), true, "verify"},
		{"wrong checksum", original, append([]byte("ffffeeee"), sums[8:]...), true, "verify"},
		{"duplicate", original, bytes.Repeat(sums, 2), true, "verify"},
		{"short read", original[:3], sums, false, "verify"},
		{"offline", nil, sums, false, "network"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			client := clientFor(func(u string) []byte {
				switch u {
				case testLatest:
					return raw
				case r.Assets[0].URL:
					return tc.body
				case r.Assets[1].URL:
					return tc.manifest
				}
				return nil
			})
			got, code := latest(client)
			if code != "" || got.Notes != "release notes" {
				t.Fatalf("%+v %s", got, code)
			}
			if tc.repin {
				got.Assets[1] = fixtureAsset("SHA256SUMS.txt", tc.manifest)
			}
			c, code := got.candidate("darwin", "arm64")
			if code != "" {
				t.Fatal(code)
			}
			var buf bytes.Buffer
			last := 0
			code = c.download(client, &buf, func(p int) {
				if p < last || p > 100 {
					t.Errorf("progress %d", p)
				}
				last = p
			})
			if code != tc.want || (code == "" && (!bytes.Equal(buf.Bytes(), original) || last != 100)) {
				t.Fatalf("download %q (%d%%), result %s", buf.Bytes(), last, code)
			}
		})
	}
}

func TestRejectIncompleteReleaseMetadata(t *testing.T) {
	r, _ := fixtureRelease([]byte("payload"))
	raw, _ := json.Marshal(r)
	for _, field := range []string{"draft", "prerelease"} {
		for _, value := range []string{"null", "missing"} {
			t.Run(field+"_"+value, func(t *testing.T) {
				var fields map[string]json.RawMessage
				if err := json.Unmarshal(raw, &fields); err != nil {
					t.Fatal(err)
				}
				if value == "missing" {
					delete(fields, field)
				} else {
					fields[field] = json.RawMessage("null")
				}
				payload, _ := json.Marshal(fields)
				result, code := latest(clientFor(func(string) []byte { return payload }))
				if code == "" {
					_, code = result.candidate("darwin", "arm64")
				}
				if code != "verify" {
					t.Fatal("treated absent stability flag as stable release")
				}
			})
		}
	}
}
