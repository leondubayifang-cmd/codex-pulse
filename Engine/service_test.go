package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"
)

type testUpdater struct{ hits, replay int }

func (u *testUpdater) Handle(b []byte) { u.hits++ }
func (u *testUpdater) Replay()         { u.replay++ }

func TestProtocolKeepsRowsPrivateWhenHidden(t *testing.T) {
	h := t.TempDir()
	i, err := openIndex(h, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer i.db.Close()
	os.MkdirAll(filepath.Join(h, "sessions"), 0700)
	os.WriteFile(filepath.Join(h, "sessions", "rollout-x.jsonl"), []byte(meta("x", "")+ctx("a", "gpt-6.3-astra")+count(early, 45, 36, 25)), 0600)
	i.sync(nil)
	u := &testUpdater{}
	var kinds []string
	now, _ := time.Parse(time.RFC3339, early)
	s := service{index: i, updater: u, send: func(v any) {
		data, e := json.Marshal(v)
		if e != nil {
			t.Fatal(e)
		}
		var msg struct {
			Type  string
			Today json.RawMessage
			Rows  []Daily
		}
		if e = json.Unmarshal(data, &msg); e != nil {
			t.Fatal(e)
		}
		kinds = append(kinds, msg.Type)
		if msg.Type == "summary" {
			var a Totals
			if json.Unmarshal(msg.Today, &a) != nil || a.Total != 45 || a.Cached != 25 {
				t.Fatal(string(msg.Today))
			}
		}
		if msg.Type == "data" && (len(msg.Rows) != 1 || msg.Rows[0].Total != 45) {
			t.Fatal(msg.Rows)
		}
	}}
	s.publish(now)
	if len(kinds) != 1 || kinds[0] != "summary" {
		t.Fatal(kinds)
	}
	cmd := func(b string) { s.handle([]byte(b), now) }
	cmd(`{"type":"show"}`)
	cmd(`{"type":"check"}`)
	cmd(`{"type":"quitForUpdate"}`)
	if kinds[len(kinds)-1] != "data" || u.hits != 1 || u.replay != 1 {
		t.Fatal(kinds, u)
	}
	cmd(`{"type":"mode","net":true}`)
	cmd(`{"type":"assign","ids":["x"],"project":"Test"}`)
	cmd(`{"type":"assign","ids":["x"]}`)
	cmd(`{"type":"mode"}`)
	if !i.net || i.overrides["x"] != "Test" {
		t.Fatal(i.net, i.overrides)
	}
	cmd(`{"type":"hide"}`)
	kinds = nil
	s.publish(now)
	for _, k := range kinds {
		if k == "data" {
			t.Fatal("visible after close")
		}
	}
}
func TestRemovedAndTruncatedJournals(t *testing.T) {
	h := t.TempDir()
	x, err := openIndex(h, t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer x.db.Close()
	os.MkdirAll(filepath.Join(h, "sessions"), 0700)
	path := filepath.Join(h, "sessions", "rollout-x.jsonl")
	os.WriteFile(path, []byte(meta("x", "")+ctx("a", "model")+count(late, 110, 100, 88)), 0600)
	x.sync(nil)
	os.Remove(path)
	x.sync(nil)
	var n int
	if err := x.db.QueryRow("SELECT count(*) FROM journals").Scan(&n); err != nil || n != 0 {
		t.Fatal("stale receipts", n, err)
	}
}
