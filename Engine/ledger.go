package main

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"time"

	"github.com/klauspost/compress/zstd"
)

// Persist numeric deltas, never a copy of the journal. Counts.Input already
// includes the cached part, and Output already includes reasoning tokens.
type Counts struct {
	Total  int64 `json:"total"`
	Input  int64 `json:"input"`
	Cached int64 `json:"cached"`
	Output int64 `json:"output"`
}
type Event struct {
	Counts
	At      int64
	Model   string
	Receipt string
}

// The first cumulative reading in a continuation may span many files.
// Only join the first request to a matching earlier checkpoint.
type Carry struct {
	Through Counts
	Last    Event
}
type Journal struct {
	Carry                                  *Carry
	ID, Parent, Name, Directory, ProjectID string
	Roots                                  []string
	Events                                 []Event
	Offset                                 int64
	Fingerprint                            string
	Turn, Model                            string
	Previous                               *Counts
	LastAt                                 int64
	Partial                                bool
}
type wireCount struct {
	Total  *int64 `json:"total_tokens"`
	Input  *int64 `json:"input_tokens"`
	Cached *int64 `json:"cached_input_tokens"`
	Output *int64 `json:"output_tokens"`
}

func (w wireCount) parts() (Counts, bool) {
	if w.Total == nil || w.Output == nil || *w.Output < 0 || *w.Total < *w.Output || *w.Total > 1<<52 {
		return Counts{}, false
	}
	v := Counts{Total: *w.Total, Output: *w.Output, Input: *w.Total - *w.Output}
	if w.Input != nil && *w.Input != v.Input {
		return Counts{}, false
	}
	if w.Cached == nil && v.Input != 0 {
		return Counts{}, false
	}
	if w.Cached != nil {
		v.Cached = *w.Cached
	}
	return v, v.Cached >= 0 && v.Cached <= v.Input
}

type logRow struct {
	Type, Timestamp string
	Payload         struct {
		Type, ID, Cwd, Model string
		ProjectID            string   `json:"project_id"`
		Roots                []string `json:"runtime_workspace_roots"`
		Parent               string   `json:"parent_thread_id"`
		Nick                 string   `json:"agent_nickname"`
		AgentPath            string   `json:"agent_path"`
		Source               json.RawMessage
		Turn                 string `json:"turn_id"`
		Info                 *struct {
			Total wireCount `json:"total_token_usage"`
			Last  wireCount `json:"last_token_usage"`
		}
	}
}

func clean(s string, n int) string {
	s = strings.TrimSpace(strings.ToValidUTF8(s, ""))
	if len(s) > 4*n {
		s = strings.ToValidUTF8(s[:4*n], "")
	}
	s = strings.Map(func(r rune) rune {
		if r < 32 || r == 127 {
			return ' '
		}
		return r
	}, s)
	runes := []rune(s)
	return string(runes[:min(len(runes), n)])
}
func digest(s string) string { sum := sha256.Sum256([]byte(s)); return hex.EncodeToString(sum[:16]) }
func (j *Journal) ingest(b []byte) {
	var row logRow
	if err := json.Unmarshal(b, &row); err != nil {
		j.Partial = true
		return
	}
	p := row.Payload
	if row.Type == "session_meta" {
		// A fork may contain another session_meta header pasted from an ancestor.
		if j.ID != "" || p.ID == "" {
			return
		}
		j.ID = strings.ToLower(clean(p.ID, 256))
		j.Directory = clean(p.Cwd, 4096)
		j.ProjectID = clean(p.ProjectID, 256)
		for _, r := range p.Roots[:min(len(p.Roots), 64)] {
			j.Roots = append(j.Roots, clean(r, 4096))
		}
		j.Name = clean(p.Nick, 100)
		if p.Parent == "" && len(p.Source) > 0 && p.Source[0] == '{' {
			var nested struct {
				Subagent struct {
					Spawn struct {
						Parent string `json:"parent_thread_id"`
						Path   string `json:"agent_path"`
					} `json:"thread_spawn"`
				}
			}
			if json.Unmarshal(p.Source, &nested) == nil {
				p.Parent = nested.Subagent.Spawn.Parent
				if p.AgentPath == "" {
					p.AgentPath = nested.Subagent.Spawn.Path
				}
			}
		}
		if j.Name == "" && strings.HasPrefix(p.AgentPath, "/root/") {
			j.Name = clean(strings.TrimPrefix(p.AgentPath, "/root/"), 120)
		}
		j.Parent = strings.ToLower(clean(p.Parent, 256))
		return
	}
	if j.ID == "" {
		return
	}
	if row.Type == "turn_context" {
		j.Model = clean(p.Model, 128)
		if p.Turn != "" {
			j.Turn = clean(p.Turn, 256)
		}
		return
	}
	if row.Type != "event_msg" {
		return
	}
	if p.Type == "task_started" || p.Type == "turn_started" {
		if p.Turn == "" || p.Turn != j.Turn {
			j.Model = ""
			j.Turn = clean(p.Turn, 256)
		}
		return
	}
	if p.Type != "token_count" || p.Info == nil {
		return
	}
	if j.Turn != "" && p.Turn != "" && j.Turn != p.Turn {
		j.Partial = true
		return
	}
	t, err := time.Parse(time.RFC3339Nano, row.Timestamp)
	if err != nil || t.Year() < 2000 || t.Year() > 2200 {
		j.Partial = true
		return
	}
	at := t.UnixMilli()
	if at < j.LastAt {
		j.Partial = true
		return
	}
	next, ok := p.Info.Total.parts()
	if !ok {
		j.Partial = true
		return
	}
	turn := j.Turn
	if turn == "" {
		turn = p.Turn
	}
	// Only exact matches in the same journal can be linked in the absence of a turn ID.
	if turn == "" {
		turn = fmt.Sprintf("%s@%d", j.ID, at)
	}
	receipt := digest(fmt.Sprintf("%s/%d/%d/%d", turn, next.Total, next.Output, next.Cached))
	prev := j.Previous
	if prev != nil && next == *prev {
		return
	}
	// A late copy must not move the baseline backwards. Only search the
	// journal on a rollback, keeping the normal append path constant-time.
	if prev != nil && next.Total <= prev.Total {
		if j.Carry != nil && j.Carry.Last.Receipt == receipt {
			return
		}
		for k := len(j.Events) - 1; k >= 0; k-- {
			if j.Events[k].Receipt == receipt {
				return
			}
		}
	}
	j.LastAt = at
	j.Previous = &next
	delta := next
	if prev != nil {
		delta = Counts{next.Total - prev.Total, next.Input - prev.Input, next.Cached - prev.Cached, next.Output - prev.Output}
	}
	// A missing baseline or counter rollback cannot make all inherited tokens
	// new. A self-contained first request is the only safe zero baseline.
	if prev == nil || delta.Total < 0 || delta.Cached < 0 || delta.Output < 0 || delta.Input < delta.Cached {
		last, valid := p.Info.Last.parts()
		if !valid || last != next {
			if prev == nil && valid && last.Total > 0 && next.Total >= last.Total {
				j.Carry = &Carry{next, Event{last, at, j.Model, receipt}}
			} else if next.Total > 0 {
				j.Partial = true
			}
			return
		}
		delta = next
	}
	if delta.Total == 0 {
		return
	}
	// Turn IDs survive fork replays even if the file's event time was rewritten.
	// A distinct child turn has its own ID, even when its root_turn_id is shared.
	j.Events = append(j.Events, Event{delta, at, j.Model, receipt})
}

func relevant(line []byte) bool {
	prefix := line[:min(640, len(line))]
	for _, tag := range []string{`"session_meta"`, `"turn_context"`, `"token_count"`, `"task_started"`, `"turn_started"`} {
		if bytes.Contains(prefix, []byte(tag)) {
			return true
		}
	}
	return false
}
func (j *Journal) consume(r io.Reader) error {
	in := bufio.NewReaderSize(r, 128*1024)
	for {
		chunk, err := in.ReadSlice('\n')
		n := len(chunk)
		keep := relevant(chunk)
		var buf []byte
		if err == bufio.ErrBufferFull {
			if keep {
				buf = append(buf, chunk...)
			}
			for err == bufio.ErrBufferFull {
				chunk, err = in.ReadSlice('\n')
				n += len(chunk)
				if keep && n > 4*1024*1024 {
					keep = false
					j.Partial = true
				}
				if keep {
					buf = append(buf, chunk...)
				}
			}
			chunk = buf
		}
		if err == io.EOF {
			break
		} // the writer may still be appending this line
		if err != nil {
			return err
		}
		j.Offset += int64(n)
		if keep {
			j.ingest(chunk)
		}
	}
	if j.ID == "" {
		return errors.New("missing session identity")
	}
	return nil
}

func boundary(f *os.File, n int64) string {
	if n <= 0 {
		return ""
	}
	k := min(int64(384), n)
	b := make([]byte, k*2)
	if _, err := f.ReadAt(b[:k], 0); err != nil {
		return ""
	}
	if _, err := f.ReadAt(b[k:], n-k); err != nil {
		return ""
	}
	return digest(string(b))
}
func scanJournal(path string, old *Journal) (*Journal, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return nil, errors.New("not a journal")
	}
	var j Journal
	if strings.HasSuffix(path, ".zst") {
		dec, err := zstd.NewReader(f, zstd.WithDecoderConcurrency(1), zstd.WithDecoderMaxMemory(128<<20))
		if err != nil {
			return nil, err
		}
		defer dec.Close()
		lim := &io.LimitedReader{R: dec, N: 2 << 30}
		if err = j.consume(lim); err != nil {
			return nil, err
		}
		if lim.N == 0 {
			return nil, errors.New("archive too large")
		}
	} else {
		if old != nil && old.Offset > 0 && old.Offset < info.Size() && old.Fingerprint != "" && old.Fingerprint == boundary(f, old.Offset) {
			j = *old
		}
		if err = j.consume(io.NewSectionReader(f, j.Offset, info.Size()-j.Offset)); err != nil {
			return nil, err
		}
		j.Fingerprint = boundary(f, j.Offset)
	}
	return &j, nil
}
