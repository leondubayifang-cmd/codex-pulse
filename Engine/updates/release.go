// Package updates checks for official Pulse releases and stages user-requested updates.
package updates

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"
)

const (
	installed   = "1.9.0"
	repo        = "leondubayifang-cmd/codex-pulse/releases"
	webURL      = "https://github.com/" + repo
	apiURL      = "https://api.github.com/repos/" + repo + "/latest"
	maxArchive  = 256 << 20
	maxManifest = 64 << 10
)

type release struct {
	Tag        string  `json:"tag_name"`
	URL        string  `json:"html_url"`
	Draft      bool    `json:"draft"`
	Prerelease bool    `json:"prerelease"`
	Notes      string  `json:"body"`
	Assets     []asset `json:"assets"`
}

type asset struct {
	Name   string `json:"name"`
	URL    string `json:"browser_download_url"`
	State  string `json:"state"`
	Digest string `json:"digest"`
	Size   int64  `json:"size"`
}

type candidate struct {
	version       string
	archive, sums asset
}

func stable(v string) ([3]uint64, bool) {
	var parts [3]uint64
	values := strings.Split(v, ".")
	if len(values) != 3 {
		return parts, false
	}
	for i, s := range values {
		n, err := strconv.ParseUint(s, 10, 16)
		if err != nil || strconv.FormatUint(n, 10) != s {
			return parts, false
		}
		parts[i] = n
	}
	return parts, true
}

func newer(v string) bool {
	target, ok := stable(v)
	current, _ := stable(installed)
	return ok && slices.Compare(target[:], current[:]) > 0
}

func (r release) candidate(goos, arch string) (candidate, string) {
	v, found := strings.CutPrefix(r.Tag, "v")
	if _, ok := stable(v); !ok || !found || r.Prerelease || r.Draft || r.URL != webURL+"/tag/"+r.Tag {
		return candidate{}, "verify"
	}
	c := candidate{version: v}
	if !newer(v) {
		return c, ""
	}
	suffix := map[string]string{
		"darwin/arm64":  "macOS-arm64.zip",
		"darwin/amd64":  "macOS-x64.zip",
		"windows/amd64": "Windows-x64.zip",
	}[goos+"/"+arch]
	if suffix == "" {
		return c, "unsupported"
	}
	archive := "Codex-Pulse-" + v + "-" + suffix
	for _, a := range r.Assets {
		var target *asset
		var limit int64
		switch a.Name {
		case archive:
			target = &c.archive
			limit = maxArchive
		case "SHA256SUMS.txt":
			target = &c.sums
			limit = maxManifest
		default:
			continue
		}
		hash, err := hex.DecodeString(strings.TrimPrefix(a.Digest, "sha256:"))
		if target.Name != "" || a.State != "uploaded" || a.Size <= 0 || a.Size > limit ||
			a.URL != webURL+"/download/"+r.Tag+"/"+a.Name || !strings.HasPrefix(a.Digest, "sha256:") ||
			err != nil || len(hash) != sha256.Size {
			return c, "verify"
		}
		*target = a
	}
	if c.archive.Name == "" {
		return c, "unsupported"
	}
	if c.sums.Name == "" {
		return c, "verify"
	}
	return c, ""
}

// Never follow metadata redirects. Only a direct official asset request may
// leave github.com, and only to GitHub's HTTPS asset store.
func redirect(req *http.Request, via []*http.Request) error {
	u := req.URL
	if len(via) != 1 || via[0].URL.Host != "github.com" || u.Scheme != "https" || u.User != nil ||
		(u.Host != "release-assets.githubusercontent.com" && u.Host != "objects.githubusercontent.com") {
		return errors.New("unexpected release redirect")
	}
	return nil
}

func get(ctx context.Context, client *http.Client, u string) (io.ReadCloser, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "Codex-Pulse-Updater")
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		resp.Body.Close()
		return nil, errors.New("release unavailable")
	}
	return resp.Body, nil
}

func latest(client *http.Client) (release, string) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	body, err := get(ctx, client, apiURL)
	if err != nil {
		return release{}, "network"
	}
	defer body.Close()
	const limit = 2 << 20
	b, err := io.ReadAll(io.LimitReader(body, limit+1))
	if err != nil {
		return release{}, "network"
	}
	// Require explicit false values for both stability flags. Missing or null
	// booleans must not silently turn into a stable release.
	r := release{Draft: true, Prerelease: true}
	if len(b) > limit || json.Unmarshal(b, &r) != nil {
		return release{}, "verify"
	}
	return r, ""
}

type progressWriter struct {
	sent, total int64
	report      func(int)
}

func (p *progressWriter) Write(b []byte) (int, error) {
	before := p.sent * 100 / p.total
	p.sent += int64(len(b))
	if pct := min(p.sent*100/p.total, 100); pct > before {
		p.report(int(pct))
	}
	return len(b), nil
}

func (a asset) fetch(client *http.Client, w io.Writer) string {
	body, err := get(context.Background(), client, a.URL)
	if err != nil {
		return "network"
	}
	defer body.Close()
	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(w, h), io.LimitReader(body, a.Size+1))
	if err != nil {
		return "network"
	}
	if n != a.Size || !strings.EqualFold(a.Digest, fmt.Sprintf("sha256:%x", h.Sum(nil))) {
		return "verify"
	}
	return ""
}

func (c candidate) download(client *http.Client, archive io.Writer, report func(int)) string {
	var manifest bytes.Buffer
	if code := c.sums.fetch(client, &manifest); code != "" {
		return code
	}
	found := false
	for line := range strings.SplitSeq(manifest.String(), "\n") {
		fields := strings.Fields(line)
		if len(fields) == 0 {
			continue
		}
		if len(fields) != 2 {
			return "verify"
		}
		if strings.TrimPrefix(fields[1], "*") == c.archive.Name {
			if found || !strings.EqualFold("sha256:"+fields[0], c.archive.Digest) {
				return "verify"
			}
			found = true
		}
	}
	if !found {
		return "verify"
	}
	return c.archive.fetch(client, io.MultiWriter(archive, &progressWriter{total: c.archive.Size, report: report}))
}
