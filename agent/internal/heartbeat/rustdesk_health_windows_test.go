//go:build windows

package heartbeat

import (
	"testing"
	"time"
)

func TestRustDeskHealthLocal(t *testing.T) {
	reason := probeRustDeskHealth()
	t.Log("read-only managed host observation:", reason)
	switch reason {
	case "healthy", "unknown", "missing", "payload", "hold", "service", "routing", "firewall", "update", "enrollment":
	default:
		t.Fatal("unexpected observation")
	}
}

func TestRustDeskHealthCache(t *testing.T) {
	now := time.Now()
	c := rustDeskHealthCache{sampled: now, started: now, reason: "healthy"}
	panicProbe := func() string { panic("unexpected") }
	if h := c.read(now.Add(time.Minute), panicProbe); h == nil || h.State != "ok" || h.AgeSeconds != 60 || h.Schema != 1 || h.Policy != "1.5.5.3" {
		t.Fatal(h)
	}
	c.running = true
	if c.read(now.Add(5*time.Minute), panicProbe) != nil {
		t.Fatal("stale success")
	}
	c.reason = "unknown"
	if c.read(now, panicProbe).State != "unknown" {
		t.Fatal("unknown must not pass")
	}
	c.reason = "service"
	if c.read(now, panicProbe).State != "issue" {
		t.Fatal("service failure must not pass")
	}
}

func TestRustDeskHealthPairs(t *testing.T) {
	const exe = "091b1413c40d9a388121b48ad0bf36f49cf16b3efda26ed60647ebf16c5f78e4"
	if rustDeskPayload(exe, "623bcadf7881742a75130a3d8d388321b180f83708d6c936b9ae25f2ecd27876") != "healthy" {
		t.Fatal("current pair")
	}
	if rustDeskPayload(exe, "5598ca6f1425aa6eccdf1812368be767d2ffce22c850ee755dab97e914b43f8f") != "update" {
		t.Fatal("previous pair")
	}
	if rustDeskPayload(exe, "") != "payload" {
		t.Fatal("incomplete pair")
	}
}
