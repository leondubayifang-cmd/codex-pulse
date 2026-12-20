package main

import (
	"database/sql"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
	"unicode/utf8"

	_ "modernc.org/sqlite"
)

type item struct {
	path        string
	size, mtime int64
}
type entry struct {
	item
	value  *Journal
	failed bool
}
type Index struct {
	home                        string
	db                          *sql.DB
	catalog                     *Catalog
	entries                     map[string]entry
	overrides                   map[string]string
	net                         bool
	total, done, errors, parsed int
}

func openIndex(home, dir string) (*Index, error) {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	db, err := sql.Open("sqlite", sqlitePath(filepath.Join(dir, "usage.sqlite"))+"?_pragma=busy_timeout(1500)&_pragma=trusted_schema(0)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	fail := func(e error) (*Index, error) { db.Close(); return nil, e }
	if _, err = db.Exec(`PRAGMA journal_mode=WAL;PRAGMA synchronous=NORMAL;
 CREATE TABLE IF NOT EXISTS journals(path TEXT PRIMARY KEY,size INTEGER,mtime INTEGER,data TEXT);
 CREATE TABLE IF NOT EXISTS overrides(id TEXT PRIMARY KEY,project TEXT NOT NULL);
 CREATE TABLE IF NOT EXISTS preferences(key TEXT PRIMARY KEY,value INTEGER NOT NULL);`); err != nil {
		return fail(err)
	}
	i := &Index{home: home, db: db, catalog: newCatalog(), entries: map[string]entry{}, overrides: map[string]string{}}
	if err = db.QueryRow("SELECT value FROM preferences WHERE key='net'").Scan(&i.net); err != nil && err != sql.ErrNoRows {
		return fail(err)
	}
	rows, err := db.Query("SELECT id, project FROM overrides")
	if err != nil {
		return fail(err)
	}
	defer rows.Close()
	for rows.Next() {
		var key, val string
		if err := rows.Scan(&key, &val); err != nil {
			return fail(err)
		}
		i.overrides[key] = val
	}
	if err = rows.Err(); err != nil {
		return fail(err)
	}
	return i, nil
}

func (i *Index) assign(ids []string, name string) error {
	name = strings.TrimSpace(name)
	if len(ids) == 0 || len(ids) > 500 || utf8.RuneCountInString(name) > 80 || clean(name, 80) != name {
		return errors.New("invalid assignment")
	}
	known := map[string]bool{}
	for _, t := range i.view(time.Now()).Threads {
		if t.ID == t.Root {
			known[t.ID] = true
		}
	}
	for _, id := range ids {
		if !known[id] {
			return errors.New("unknown thread")
		}
	}
	tx, err := i.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for _, id := range ids {
		if name == "" {
			_, err = tx.Exec("DELETE FROM overrides WHERE id=?", id)
		} else {
			_, err = tx.Exec("INSERT OR REPLACE INTO overrides(id,project) VALUES(?,?)", id, name)
		}
		if err != nil {
			return err
		}
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	for _, id := range ids {
		if name == "" {
			delete(i.overrides, id)
		} else {
			i.overrides[id] = name
		}
	}
	return nil
}
func (i *Index) setNet(v bool) error {
	if _, err := i.db.Exec("INSERT OR REPLACE INTO preferences(key,value) VALUES('net',?)", v); err != nil {
		return err
	}
	i.net = v
	return nil
}
func (i *Index) view(now time.Time) Report {
	list := make([]*Journal, 0, len(i.entries))
	for _, e := range i.entries {
		if e.value != nil {
			list = append(list, e.value)
		}
	}
	r := report(list, i.catalog, i.overrides, now)
	r.Net = i.net
	r.Processed = i.done
	r.Files = i.total
	r.Issues += i.errors
	r.Partial = i.done < i.total
	return r
}

func inventory(home string) ([]item, int) {
	files := []item{}
	faults := 0
	for _, sub := range []string{"sessions", "archived_sessions"} {
		root := filepath.Join(home, sub)
		if _, err := os.Lstat(root); errors.Is(err, fs.ErrNotExist) {
			continue
		}
		_ = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
			if err != nil {
				faults++
				return nil
			}
			if d.IsDir() {
				return nil
			}
			n := d.Name()
			if !d.Type().IsRegular() || !strings.HasPrefix(n, "rollout-") || !(strings.HasSuffix(n, ".jsonl") || strings.HasSuffix(n, ".jsonl.zst")) {
				return nil
			}
			stat, err := d.Info()
			if err != nil {
				faults++
				return nil
			}
			files = append(files, item{path, stat.Size(), stat.ModTime().UnixNano()})
			return nil
		})
	}
	sort.Slice(files, func(x, y int) bool {
		a, b := files[x], files[y]
		if a.mtime != b.mtime {
			return a.mtime > b.mtime
		}
		return a.path < b.path
	})
	return files, faults
}
func (i *Index) refresh(f item) entry {
	old, exists := i.entries[f.path]
	if exists && old.item == f && !old.failed {
		return old
	}
	key := digest(f.path)
	if !exists {
		var size, stamp int64
		var blob []byte
		if err := i.db.QueryRow("SELECT size,mtime,data FROM journals WHERE path=?", key).Scan(&size, &stamp, &blob); err == nil {
			var j Journal
			if json.Unmarshal(blob, &j) == nil && j.ID != "" {
				if size == f.size && stamp == f.mtime {
					return entry{f, &j, false}
				}
				if size < f.size {
					old.value = &j
				}
			}
		}
	}
	i.parsed++
	j, err := scanJournal(f.path, old.value)
	if err != nil {
		return entry{f, nil, true}
	}
	blob, err := json.Marshal(j)
	if err == nil {
		_, err = i.db.Exec("INSERT OR REPLACE INTO journals(path,size,mtime,data) VALUES(?,?,?,?)", key, f.size, f.mtime, string(blob))
	}
	return entry{f, j, err != nil}
}

// The caller services UI requests between files. Work is serialized so an
// incomplete row, interrupted pass or crash never leaves a half-written entry.
func (i *Index) sync(progress func(bool) bool) {
	files, failures := inventory(i.home)
	i.parsed = 0
	i.errors = failures
	i.total = len(files)
	i.done = 0
	live := map[string]bool{}
	for _, f := range files {
		live[f.path] = true
	}
	prune := len(i.entries) == 0
	for p := range i.entries {
		if !live[p] {
			delete(i.entries, p)
			prune = true
		}
	}
	i.catalog = loadCatalog(i.home)
	cold := len(i.entries) == 0
	for _, f := range files {
		e := i.refresh(f)
		i.entries[f.path] = e
		if e.failed {
			i.errors++
		}
		i.done++
		if progress != nil && !progress(cold) {
			return
		}
	}

	if prune && failures == 0 {
		i.prune(live)
	}
}

// Remove stale measurements after a complete walk. Preserve explicit user
// assignments even if a conversation temporarily disappears from the journal.
func (i *Index) prune(live map[string]bool) {
	fresh := map[string]bool{}
	for path := range live {
		fresh[digest(path)] = true
	}
	rows, err := i.db.Query("SELECT path FROM journals")
	if err != nil {
		return
	}
	var stale []string
	for rows.Next() {
		var key string
		if rows.Scan(&key) == nil && !fresh[key] {
			stale = append(stale, key)
		}
	}
	rows.Close()
	for _, key := range stale {
		_, _ = i.db.Exec("DELETE FROM journals WHERE path=?", key)
	}
}
