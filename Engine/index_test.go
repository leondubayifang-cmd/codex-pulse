package main

import (
	"database/sql"
	"encoding/json"
	"github.com/klauspost/compress/zstd"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestIndexLocalCatalogAndPersistentBulkOverride(t *testing.T) {
	home := t.TempDir()
	store := t.TempDir()
	must := func(e error) {
		t.Helper()
		if e != nil {
			t.Fatal(e)
		}
	}
	p := filepath.Join(home, "sessions", "2026", "02", "01")
	must(os.MkdirAll(p, 0700))
	write := func(f, s string) { must(os.WriteFile(filepath.Join(p, f), []byte(s), 0600)) }
	write("rollout-a.jsonl", meta("a", "")+ctx("a1", "gpt-6.2-sol")+count(early, 10, 9, 1)+`{"type":"response_item","payload":{"text":"NEVER_CACHE_MESSAGE"}}`+"\n")
	write("rollout-b.jsonl", meta("b", "")+ctx("b1", "gpt-6.2-sol")+count(late, 20, 16, 2))
	write("rollout-c.jsonl", meta("c", "")+ctx("c1", "gpt-6.2-sol")+count(late, 5, 4, 1))
	must(os.WriteFile(filepath.Join(home, "session_index.jsonl"), []byte(`{"id":"a","thread_name":"Design"}`+"\n"), 0600))
	testdb, e := sql.Open("sqlite", filepath.Join(home, "state_10.sqlite"))
	must(e)
	_, e = testdb.Exec(`CREATE TABLE projects(id,name); INSERT INTO projects VALUES('p','Design tools');
 CREATE TABLE project_roots(project_id,path); INSERT INTO project_roots VALUES('p','/src/alpha');
 CREATE TABLE thread_spawn_edges(parent_thread_id,child_thread_id);INSERT INTO thread_spawn_edges VALUES('b','c');
 CREATE TABLE threads(id,project_id,name);INSERT INTO threads VALUES('a','p','Draft');`)
	must(e)
	must(testdb.Close())
	now, _ := time.Parse(time.RFC3339, late)
	x, err := openIndex(home, store)
	must(err)
	x.sync(nil)
	v := x.view(now)
	if v.Month.Total != 25 || len(v.Threads) != 3 || v.Threads[0].Title != "Design" || v.Threads[1].Project != "Design tools" || v.Threads[2].Root != "b" {
		t.Fatal(v)
	}
	must(x.assign([]string{"a", "b"}, "My team"))
	must(x.setNet(true))
	if err = x.assign([]string{"missing", "a"}, "partial"); err == nil {
		t.Fatal("expected atomic rejection")
	}
	must(x.db.Close())
	x, err = openIndex(home, store)
	must(err)
	defer x.db.Close()
	x.sync(nil)
	v = x.view(now)
	if !v.Net || v.Month.Total != 25 || v.Issues != 0 || x.parsed != 0 {
		t.Fatal(v, x.parsed)
	}
	for _, th := range v.Threads {
		if !th.Manual || th.Project != "My team" {
			t.Fatal(th)
		}
	}
	must(x.assign([]string{"a", "b"}, ""))
	if x.view(now).Threads[0].Manual {
		t.Fatal("reset lost")
	}
	var doc string
	must(x.db.QueryRow("SELECT data FROM journals WHERE data LIKE '%a1%'").Scan(&doc))
	if strings.Contains(doc, "NEVER_CACHE_MESSAGE") || !json.Valid([]byte(doc)) {
		t.Fatal("unexpected cache content")
	}
	f, err := os.OpenFile(filepath.Join(p, "rollout-b.jsonl"), os.O_WRONLY|os.O_APPEND, 0600)
	must(err)
	_, err = f.WriteString(count(late, 31, 21, 5))
	must(err)
	must(f.Close())
	x.sync(nil)
	if x.parsed != 1 || x.view(now).TodayTotal.Total != 36 {
		t.Fatal("incremental", x.parsed, x.view(now).TodayTotal)
	}
}
func TestArchivedCopyAndBadFile(t *testing.T) {
	h := t.TempDir()
	i, err := openIndex(h, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer i.db.Close()
	text := []byte(meta("x", "") + ctx("t", "gpt-6.3-astra") + count(early, 100, 90, 1))
	for _, d := range []string{"sessions", "archived_sessions"} {
		os.MkdirAll(filepath.Join(h, d), 0700)
	}
	z, _ := zstd.NewWriter(nil)
	defer z.Close()
	os.WriteFile(filepath.Join(h, "archived_sessions", "rollout-other.jsonl.zst"), z.EncodeAll(text, nil), 0600)
	os.WriteFile(filepath.Join(h, "sessions", "rollout-x.jsonl"), text, 0600)
	os.WriteFile(filepath.Join(h, "sessions", "rollout-bad.jsonl.zst"), []byte("not zstd"), 0600)
	i.sync(nil)
	now, _ := time.Parse(time.RFC3339, early)
	v := i.view(now)
	if v.Issues != 1 || v.Month.Total != 100 || v.Processed != 3 {
		t.Fatal(v)
	}
}

func TestDesktopAssignmentsPrecedePathsAndRespectManualChanges(t *testing.T) {
	h := t.TempDir()
	doc := `{"local-projects":{"one":{"id":"one","name":"Legacy label"},"two":{"id":"two","name":"Independent"}},
 "app-server-project-id-by-legacy-project-id-by-host":{"local-device":{"one":"real"}},
 "thread-project-assignments":{"a":{"projectKind":"local","projectId":"one"},"b":{"projectKind":"local","projectId":"two"},"c":{"projectKind":"local","projectId":"one"}},
 "projectless-thread-ids":["d"],"other":{"chat":"ignore this"}}`
	if err := os.WriteFile(filepath.Join(h, ".codex-global-state.json"), []byte(doc), 0600); err != nil {
		t.Fatal(err)
	}
	c := newCatalog()
	c.Projects["real"] = "Renamed"
	c.Projects["recent"] = "State DB"
	c.Ownership["c"] = "recent"
	c.Paths[canonical("/src/alpha")] = []string{"real"}
	c.readDesktop(filepath.Join(h, ".codex-global-state.json"))
	var logs []*Journal
	for _, id := range []string{"a", "b", "c", "d"} {
		logs = append(logs, readFixture(t, meta(id, "")))
	}
	v := report(logs, c, nil, time.Now())
	for k, want := range []string{"Renamed", "Independent", "State DB", ""} {
		if v.Threads[k].Project != want {
			t.Fatal(k, v.Threads)
		}
	}
	if report(logs, c, map[string]string{"a": "Manual"}, time.Now()).Threads[0].Project != "Manual" {
		t.Fatal("overrode user choice")
	}
}
