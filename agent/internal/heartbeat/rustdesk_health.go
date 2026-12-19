package heartbeat

import (
	"sync"
	"time"
)

// RustDeskHealth deliberately excludes configuration values, paths and errors.
type RustDeskHealth struct {
	Schema     int    `json:"schema"`
	State      string `json:"state"`
	Reason     string `json:"reason"`
	Policy     string `json:"policy"`
	AgeSeconds int    `json:"ageSeconds"`
}

type rustDeskHealthCache struct {
	mu      sync.Mutex
	started time.Time
	sampled time.Time
	reason  string
	running bool
}

func (c *rustDeskHealthCache) read(now time.Time, probe func() string) *RustDeskHealth {
	c.mu.Lock()
	defer c.mu.Unlock()
	// Only one worker per service, even if an OS provider is unavailable.
	if !c.running && (c.started.IsZero() || now.Sub(c.started) >= 4*time.Minute) {
		c.running = true
		c.started = now
		go func() {
			reason := "unknown"
			defer func() {
				if recover() != nil {
					reason = "unknown"
				}
				c.mu.Lock()
				c.sampled, c.reason, c.running = now, reason, false
				c.mu.Unlock()
			}()
			reason = probe()
		}()
	}
	age := now.Sub(c.sampled)
	if c.sampled.IsZero() || age < 0 || age >= 5*time.Minute {
		return nil
	}
	state := "issue"
	switch c.reason {
	case "healthy":
		state = "ok"
	case "unknown":
		state = "unknown"
	}
	return &RustDeskHealth{Schema: 1, State: state, Reason: c.reason, Policy: "1.5.5.3", AgeSeconds: int(age / time.Second)}
}
