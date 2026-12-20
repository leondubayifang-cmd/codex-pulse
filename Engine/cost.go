package main

// USD per million tokens at published Standard rates, 2026-12-20.
// https://help.openai.com/en/articles/20001415-chatgpt-rate-card-for-enterprise-usd-pricing
// Comparable estimates only, not API invoices, credits, or subscription balances.
type price struct{ input, cached, output float64 }

var standard = map[string]price{
	"gpt-6.3-astra": {8, .4, 40}, "gpt-6.2-astra": {8, .4, 40},
	"gpt-6.3-astra-law": {8, .4, 40}, "gpt-6.2-astra-law": {8, .4, 40},
	"gpt-6.2-sol": {2, .1, 10}, "gpt-6.2-sol-work": {2, .1, 10}, "gpt-6.1-sol": {2, .1, 10},
	"gpt-6.1-terra": {1, .05, 5}, "gpt-6-astra": {10, 1, 50}, "gpt-6-astra-law": {10, 1, 50},
	"gpt-6-sol": {2, .2, 10}, "gpt-6-luna": {.1, .01, .5},
	"gpt-5.6-sol": {5, .5, 30}, "gpt-5.6-terra": {2, .2, 12}, "gpt-5.6-luna": {.2, .02, 1.2},
	"gpt-6-rosalind": {10, 1, 50}, "gpt-5.5-rosalind": {5, .5, 25}, "gpt-5.5-rosalind-discovery": {5, .5, 25},
	"gpt-6-cyber": {20, 2, 100}, "gpt-5.5-cyber": {12.5, 1.25, 75}, "gpt-5.6-cyber": {12.5, 1.25, 75},
	"gpt-5.3-codex": {1.75, .175, 14}, "gpt-5.3": {1.75, .175, 14},
}

type Totals struct {
	Counts
	InputUSD  float64 `json:"inputUSD"`
	CachedUSD float64 `json:"cachedUSD"`
	OutputUSD float64 `json:"outputUSD"`
	SavedUSD  float64 `json:"savedUSD"`
	Unpriced  int64   `json:"unpriced"`
}

func usageCost(model string, c Counts) Totals {
	t := Totals{Counts: c}
	p, ok := standard[model]
	if !ok {
		t.Unpriced = c.Total
		return t
	}
	t.InputUSD = float64(c.Input-c.Cached) * p.input / 1e6
	t.CachedUSD = float64(c.Cached) * p.cached / 1e6
	t.OutputUSD = float64(c.Output) * p.output / 1e6
	t.SavedUSD = float64(c.Cached) * (p.input - p.cached) / 1e6
	return t
}
func (c *Counts) add(n Counts) {
	c.Total += n.Total
	c.Cached += n.Cached
	c.Input += n.Input
	c.Output += n.Output
}
func (t *Totals) add(n Totals) {
	t.Counts.add(n.Counts)
	t.InputUSD += n.InputUSD
	t.CachedUSD += n.CachedUSD
	t.OutputUSD += n.OutputUSD
	t.SavedUSD += n.SavedUSD
	t.Unpriced += n.Unpriced
}
