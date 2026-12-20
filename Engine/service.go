package main

import (
	"encoding/json"
	"time"
)

type updateService interface {
	Handle([]byte)
	Replay()
}

type service struct {
	index   *Index
	updater updateService
	send    func(any)
	visible bool
	last    string
}
type summary struct {
	Type    string `json:"type"`
	Today   Totals `json:"today"`
	Month   Totals `json:"month"`
	Partial bool   `json:"partial"`
	Net     bool   `json:"net"`
}

func (s *service) problem(code string) {
	s.send(map[string]string{"type": "statsError", "message": code})
}
func (s *service) publish(now time.Time) {
	if s.index == nil {
		s.problem("index")
		return
	}
	v := s.index.view(now)
	short := summary{"summary", v.TodayTotal, v.Month, v.Partial, v.Net}
	var val any = short
	if s.visible {
		val = v
	}
	raw, err := json.Marshal(val)
	if err != nil {
		s.problem("index")
		return
	}
	key := digest(string(raw))
	if key == s.last {
		return
	}
	s.last = key
	s.send(short)
	if s.visible {
		s.send(json.RawMessage(raw))
	}
}

func (s *service) handle(line []byte, now time.Time) {
	var msg struct {
		Type    string
		Project *string
		IDs     []string
		Net     *bool
	}
	if json.Unmarshal(line, &msg) != nil {
		return
	}
	switch msg.Type {
	case "show":
		s.visible = true
		s.updater.Replay()
	case "hide":
		s.visible = false
		return
	case "assign":
		if s.index == nil || msg.Project == nil || s.index.assign(msg.IDs, *msg.Project) != nil {
			s.problem("assign")
			return
		}
	case "mode":
		if s.index == nil || msg.Net == nil || s.index.setNet(*msg.Net) != nil {
			s.problem("mode")
			return
		}
	case "auto", "check", "install":
		s.updater.Handle(line)
		return
	default:
		return
	}
	s.last = ""
	s.publish(now)
}

// The index has a single owner. Interleave commands between files, including
// during the very first scan. The tray receives no conversation list.
func (s *service) run(commands <-chan []byte) {
	for {
		stopped := false
		progressAt := time.Now().Add(250 * time.Millisecond)
		if s.index != nil {
			s.index.sync(func(cold bool) bool {
				select {
				case line, ok := <-commands:
					if !ok {
						stopped = true
						return false
					}
					s.handle(line, time.Now())
				default:
				}
				if cold && time.Now().After(progressAt) {
					s.publish(time.Now())
					progressAt = time.Now().Add(time.Second)
				}
				return true
			})
		}
		if stopped {
			return
		}
		s.publish(time.Now())
		delay := 15 * time.Second
		if s.visible {
			delay = 5 * time.Second
		}
		timer := time.NewTimer(delay)
	wait:
		for {
			select {
			case line, ok := <-commands:
				if !ok {
					timer.Stop()
					return
				}
				before := s.visible
				s.handle(line, time.Now())
				if !before && s.visible {
					timer.Reset(time.Second)
				}
			case <-timer.C:
				break wait
			}
		}
	}
}
