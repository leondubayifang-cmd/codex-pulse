package main

import (
	"strings"
	"testing"
	"time"
)

func TestGroupingAndConservation(t *testing.T) {
	c := newCatalog()
	c.Projects["p"] = "Alpha"
	c.Projects["q"] = "Beta"
	c.Paths["/src/alpha"] = []string{"p", "q"}
	c.Paths["/src/alpha/app"] = []string{"p"}
	a := readFixture(t, meta("parent", "")+ctx("one", "gpt-6.3-astra")+count(early, 140, 110, 15))
	b := readFixture(t, meta("child", "parent")+ctx("two", "gpt-6.3-astra")+count(early, 140, 110, 15))
	d := readFixture(t, meta("grandchild", "child")+ctx("three", "missing")+count(early, 35, 24, 10))
	now, _ := time.Parse(time.RFC3339, early)
	grouped := func(o map[string]string) Report { return report([]*Journal{b, a, d}, c, o, now) }
	v := grouped(nil)
	if v.TodayTotal.Total != 315 || v.TodayTotal.Unpriced != 35 || len(v.Threads) != 3 {
		t.Fatalf("lost child or duplicate %+v", v)
	}
	for _, th := range v.Threads {
		if th.Root != "parent" || th.Project != "" {
			t.Fatal("ambiguous project", th)
		}
	}
	a.Directory = "/src/alpha/app/inner"
	for _, th := range grouped(nil).Threads {
		if th.Project != "Alpha" {
			t.Fatal("deepest valid root", th)
		}
	}
	for _, th := range grouped(map[string]string{"parent": "Reassigned"}).Threads {
		if !th.Manual || th.Project != "Reassigned" {
			t.Fatal("override", th)
		}
	}
}
func TestDifferentRootsAndStandaloneCopies(t *testing.T) {
	a := readFixture(t, meta("a", "")+ctx("one", "gpt-6.2-sol")+count(early, 10, 9, 4))
	b := readFixture(t, meta("b", "")+ctx("two", "gpt-6.2-sol")+count(early, 10, 9, 4))
	now, _ := time.Parse(time.RFC3339, early)
	v := report([]*Journal{a, b}, newCatalog(), nil, now)
	if v.TodayTotal.Total != 20 {
		t.Fatal(v)
	}
}

func TestSplitThreadResumesAcrossArchives(t *testing.T) {
	a := readFixture(t, meta("thread", "")+ctx("turnA", "gpt-6.3-astra")+count(early, 100, 80, 40))
	last := count(late, 150, 120, 60)
	last = strings.Replace(last, `"last_token_usage":{"total_tokens":150,"input_tokens":120,"cached_input_tokens":60,"output_tokens":30}`, `"last_token_usage":{"total_tokens":50,"input_tokens":40,"cached_input_tokens":20,"output_tokens":10}`, 1)
	b := readFixture(t, meta("thread", "")+ctx("turnB", "gpt-6.2-sol")+last+count(late, 185, 150, 76))
	v := report([]*Journal{b, a, a}, newCatalog(), nil, time.Date(2026, 2, 1, 1, 0, 0, 0, time.UTC))
	if v.TodayTotal.Total != 85 || v.Issues != 0 || len(v.Rows) != 2 || v.Rows[1].Total != 100 {
		t.Fatalf("missing segment or count duplicated %+v", v)
	}
}
func TestOneThreadWithTwoIndependentCounterSegments(t *testing.T) {
	a := readFixture(t, meta("x", "")+ctx("first", "gpt-6.1-sol")+count(early, 50, 40, 20))
	b := readFixture(t, meta("x", "")+ctx("second", "gpt-6.1-sol")+count(late, 65, 52, 30))
	v := report([]*Journal{a, b}, newCatalog(), nil, time.Now().UTC())
	if len(v.Rows) != 2 || v.Rows[0].Total != 65 || v.Rows[1].Total != 50 {
		t.Fatal(v.Rows)
	}
}
