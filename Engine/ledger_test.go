package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"github.com/klauspost/compress/zstd"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func meta(id, parent string) string {
	return fmt.Sprintf("{\"type\":\"session_meta\",\"payload\":{\"id\":%q,\"cwd\":\"/src/alpha\",\"parent_thread_id\":%q}}\n", id, parent)
}
func ctx(turn, model string) string {
	return fmt.Sprintf("{\"type\":\"turn_context\",\"payload\":{\"turn_id\":%q,\"model\":%q}}\n", turn, model)
}
func count(at string, total, input, cached int64) string {
	d := fmt.Sprintf(`{"total_tokens":%d,"input_tokens":%d,"cached_input_tokens":%d,"output_tokens":%d}`, total, input, cached, total-input)
	return fmt.Sprintf(`{"timestamp":"%s","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":%s,"last_token_usage":%s}}}`+"\n", at, d, d)
}

const early = "2026-01-31T23:59:59Z"
const late = "2026-02-01T00:00:10Z"

func readFixture(t *testing.T, s string) *Journal {
	t.Helper()
	var j Journal
	if err := j.consume(bytes.NewBufferString(s)); err != nil {
		t.Fatal(err)
	}
	return &j
}
func TestMidnightAndCopies(t *testing.T) {
	src := meta("a", "") + ctx("turn-1", "gpt-6.3-astra") + count(early, 120, 100, 70) + count(late, 120, 100, 70) + count(late, 180, 145, 90)
	j := readFixture(t, src)
	if len(j.Events) != 2 || j.Events[1].Total != 60 || j.Events[1].Cached != 20 {
		t.Fatalf("invalid increments %+v", j.Events)
	}
	dup := readFixture(t, meta("b", "a")+meta("a", "")+ctx("turn-1", "gpt-6.3-astra")+count(early, 120, 100, 70)+ctx("new", "gpt-6.3-astra")+count(late, 220, 180, 80))
	if dup.ID != "b" {
		t.Fatal("replayed metadata replaced owner")
	}
	view := report([]*Journal{j, j, dup}, newCatalog(), nil, time.Date(2026, 2, 1, 0, 2, 0, 0, time.UTC))
	if view.TodayTotal.Total != 160 || view.Month.Total != 160 || len(view.Threads) != 2 {
		t.Fatalf("double count %+v", view)
	}
	for _, x := range view.Threads {
		if x.Root != "a" {
			t.Fatal("orphaned", x)
		}
	}
	local := report([]*Journal{j}, newCatalog(), nil, time.Date(2026, 2, 1, 9, 0, 0, 0, time.FixedZone("east", 28800)))
	if local.TodayTotal.Total != 180 {
		t.Fatal("local day boundary", local.TodayTotal)
	}
}
func TestComponentsAndUnknownRate(t *testing.T) {
	t1 := usageCost("gpt-6.3-astra", Counts{Total: 10100000, Input: 10000000, Cached: 9000000, Output: 100000})
	if t1.InputUSD != 8 || t1.CachedUSD != 3.6 || t1.OutputUSD != 4 || t1.SavedUSD != 68.4 || t1.Unpriced != 0 {
		t.Fatal(t1)
	}
	if x := usageCost("unrecognized", t1.Counts); x.Unpriced != 10100000 || x.InputUSD != 0 {
		t.Fatal("unknown pricing", x)
	}
}
func TestCounterResetAndNoPhantomUsage(t *testing.T) {
	good := count(early, 130, 110, 5)
	j := readFixture(t, meta("a", "")+ctx("x", "m")+good+count(late, 10, 8, 2)+count(late, 14, 11, 3))
	if len(j.Events) != 3 || j.Events[1].Total != 10 || j.Events[2].Total != 4 {
		t.Fatal(j.Events)
	}
	var record map[string]any
	json.Unmarshal([]byte(good), &record)
	info := record["payload"].(map[string]any)["info"].(map[string]any)
	delete(info, "last_token_usage")
	broken, _ := json.Marshal(record)
	j = readFixture(t, meta("fork", "")+string(broken)+"\n"+count(late, 150, 126, 6))
	if len(j.Events) != 1 || j.Events[0].Total != 20 || !j.Partial {
		t.Fatalf("inherited counters counted or failure hidden %+v", j)
	}
}
func TestIncrementalAppendTruncateAndZstd(t *testing.T) {
	dir := t.TempDir()
	f := filepath.Join(dir, "rollout-a.jsonl")
	write := func(p string, b []byte) {
		if err := os.WriteFile(p, b, 0600); err != nil {
			t.Fatal(err)
		}
	}
	base := meta("a", "") + ctx("t", "gpt-6.2-sol") + count(early, 100, 80, 50)
	more := count(late, 134, 108, 53)
	write(f, []byte(base+more[:14]))
	j, err := scanJournal(f, nil)
	if err != nil || len(j.Events) != 1 {
		t.Fatal(err)
	}
	write(f, []byte(base+more))
	j, err = scanJournal(f, j)
	if err != nil || len(j.Events) != 2 || j.Events[1].Total != 34 {
		t.Fatal("append", err, j)
	}
	changed := meta("new", "") + ctx("t2", "gpt-6.3-astra") + count(early, 7, 5, 1)
	write(f, []byte(changed))
	j, err = scanJournal(f, j)
	if err != nil || j.ID != "new" || len(j.Events) != 1 {
		t.Fatal("truncated", j, err)
	}
	encoder, _ := zstd.NewWriter(nil)
	defer encoder.Close()
	write(f+".zst", encoder.EncodeAll([]byte(base+more), nil))
	got, err := scanJournal(f+".zst", nil)
	if err != nil || len(got.Events) != 2 {
		t.Fatal("compressed", err, got)
	}
}
func TestLateReceiptMustNotRebaseNextIncrement(t *testing.T) {
	s := meta("x", "") + ctx("a", "gpt-6.3-astra") + count(early, 45, 40, 15) + count(early, 75, 60, 22) + count(late, 45, 40, 15) + count(late, 100, 80, 30)
	j := readFixture(t, s)
	view := report([]*Journal{j}, newCatalog(), nil, time.Now().UTC())
	if len(view.Rows) != 2 || view.Rows[0].Total != 25 || view.Rows[1].Total != 75 {
		t.Fatalf("replayed delta attributed twice %+v", view.Rows)
	}
}
