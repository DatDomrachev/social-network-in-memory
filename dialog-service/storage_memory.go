package main

import (
	"sort"
	"sync"
	"time"
	"context"
)

type memoryStore struct {
	mu      sync.RWMutex
	dialogs map[string][]*DialogMessage
}

func NewMemoryStorage() DialogStorage {
	return &memoryStore{dialogs: make(map[string][]*DialogMessage)}
}

func (m *memoryStore) Init(_ context.Context) error { return nil }
func (m *memoryStore) Close() error                 { return nil }

func key(a, b string) string {
	if a < b {
		return a + "_" + b
	}
	return b + "_" + a
}

func (m *memoryStore) Send(_ context.Context, from, to, text string, ts time.Time) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	k := key(from, to)
	m.dialogs[k] = append(m.dialogs[k], &DialogMessage{From: from, To: to, Text: text, Timestamp: ts})
	return nil
}

func (m *memoryStore) List(_ context.Context, a, b string, limit, offset int) ([]*DialogMessage, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	k := key(a, b)
	msgs := m.dialogs[k]
	if len(msgs) == 0 {
		return []*DialogMessage{}, nil
	}
	// гарантируем порядок по времени
	out := append([]*DialogMessage{}, msgs...)
	sort.Slice(out, func(i, j int) bool { return out[i].Timestamp.Before(out[j].Timestamp) })
	if offset > len(out) {
		return []*DialogMessage{}, nil
	}
	end := offset + limit
	if end > len(out) {
		end = len(out)
	}
	return out[offset:end], nil
}

func splitKey(k string) (string, string) {
	for i := 0; i < len(k); i++ {
		if k[i] == '_' {
			return k[:i], k[i+1:]
		}
	}
	return k, ""
}

func (m *memoryStore) DialogsForUser(_ context.Context, user string, limit, offset int) ([]*DialogPreview, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()

	type agg struct{ peer string; text string; ts time.Time }
	latest := make(map[string]agg)

	for k, msgs := range m.dialogs {
		a, b := splitKey(k)
		var peer string
		if a == user {
			peer = b
		} else if b == user {
			peer = a
		} else {
			continue
		}
		if len(msgs) == 0 {
			continue
		}
		// найдём последнее сообщение по ts
		last := msgs[0]
		for _, mm := range msgs {
			if mm.Timestamp.After(last.Timestamp) {
				last = mm
			}
		}
		latest[k] = agg{peer: peer, text: last.Text, ts: last.Timestamp}
	}

	// в слайс + сортировка по ts desc
	out := make([]*DialogPreview, 0, len(latest))
	for _, v := range latest {
		out = append(out, &DialogPreview{Peer: v.peer, LastText: v.text, LastTimestamp: v.ts})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].LastTimestamp.After(out[j].LastTimestamp) })

	// пэйджинг
	if offset > len(out) {
		return []*DialogPreview{}, nil
	}
	end := offset + limit
	if end > len(out) {
		end = len(out)
	}
	return out[offset:end], nil
}
