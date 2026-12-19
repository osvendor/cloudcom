//go:build !windows

package heartbeat

func (h *Heartbeat) rustDeskHealthForBeat() *RustDeskHealth { return nil }
