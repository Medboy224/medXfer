package diag

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/Medboy224/medXfer/pkg/engine"
)

func sampleTracker(name string) *TransferSessionTracker {
	tr := NewTransferSessionTracker(name, 3, 300*1024*1024)
	for i := 0; i < 8; i++ {
		tr.RecordSample(engine.TransferStats{
			SpeedMBps: 40, DiskWriteLatencyMs: 2, NetReadLatencyMs: 9, Bottleneck: "NETWORK",
		}, float64(i*12))
	}
	tr.RecordRetry()
	tr.RecordRetry()
	return tr
}

// DEV-05: by default a report names no file, address or host.
func TestReportHasNoIdentifyingDataByDefault(t *testing.T) {
	name := "Contrat-secret-2026.pdf"
	r := sampleTracker(name).GenerateReport(ReportOptions{})
	data, err := json.Marshal(r)
	if err != nil {
		t.Fatal(err)
	}
	host, _ := os.Hostname()
	for _, forbidden := range []string{name, "Contrat", "127.0.0.1", "transfer_name"} {
		if strings.Contains(string(data), forbidden) {
			t.Errorf("default report contains %q:\n%s", forbidden, data)
		}
	}
	if host != "" && strings.Contains(string(data), host) {
		t.Errorf("default report contains the host name %q", host)
	}
	if r.SchemaVersion != SchemaVersion || r.OS == "" || r.Arch == "" || r.GeneratedAt.IsZero() {
		t.Errorf("report header incomplete: %+v", r)
	}
	if r.Retries != 2 {
		t.Errorf("Retries = %d; want 2", r.Retries)
	}

	named := sampleTracker(name).GenerateReport(ReportOptions{IncludeNames: true})
	if named.TransferName != name || !strings.Contains(named.FormattedReport, name) {
		t.Errorf("IncludeNames did not add the name: %q", named.TransferName)
	}
}

func TestSaveLoadAndRotateReports(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "reports")
	base := sampleTracker("x").GenerateReport(ReportOptions{})
	var paths []string
	for i := 0; i < 5; i++ {
		r := *base
		r.GeneratedAt = base.GeneratedAt.Add(time.Duration(i) * time.Second)
		p, err := SaveReport(dir, &r, 3)
		if err != nil {
			t.Fatal(err)
		}
		paths = append(paths, p)
	}
	files, err := ListReports(dir)
	if err != nil {
		t.Fatal(err)
	}
	if len(files) != 3 || files[0] != paths[2] || files[2] != paths[4] {
		t.Fatalf("kept %v; want the 3 newest of %v", files, paths)
	}
	got, err := LoadReport(files[2])
	if err != nil {
		t.Fatal(err)
	}
	if got.AvgSpeedMBps != base.AvgSpeedMBps || got.Retries != base.Retries || len(got.PhaseSamples) != 4 {
		t.Fatalf("round trip changed the report: %+v", got)
	}
	if left, _ := filepath.Glob(filepath.Join(dir, ".report-*")); len(left) != 0 {
		t.Fatalf("temporary files left behind: %v", left)
	}
}

func TestLoadReportRejectsUnknownSchema(t *testing.T) {
	dir := t.TempDir()
	for name, content := range map[string]string{
		"none.json":   `{"avg_speed_mbps": 3}`,
		"future.json": `{"schema_version": 99}`,
		"bad.json":    `not json`,
	} {
		p := filepath.Join(dir, name)
		_ = os.WriteFile(p, []byte(content), 0o644)
		if _, err := LoadReport(p); err == nil {
			t.Errorf("LoadReport(%s) accepted %s", name, content)
		}
	}
}

// Two reports of the same millisecond are both kept: the sender and the receiver of a transfer
// on one device, or the command line next to the application, save theirs at the same moment
// (#304). The second one replaced the first.
func TestSaveReportKeepsTwoReportsOfTheSameMoment(t *testing.T) {
	dir := t.TempDir()
	at := time.Date(2026, 11, 28, 17, 6, 22, 264_000_000, time.UTC)
	for _, outcome := range []string{OutcomeCompleted, OutcomeFailed} {
		if _, err := SaveReport(dir, &Report{SchemaVersion: SchemaVersion, GeneratedAt: at, Outcome: outcome}, 10); err != nil {
			t.Fatal(err)
		}
	}
	files, err := ListReports(dir)
	if err != nil || len(files) != 2 {
		t.Fatalf("%d reports kept (%v); want 2", len(files), err)
	}
}

// A comparison shows what tells two transfers apart, beyond the speed (#304): the time of each
// stage, the limiting stage, and the Wi-Fi, its frequency and another network.
func metrics(c Comparison) map[string]Delta {
	m := map[string]Delta{}
	for _, d := range c.Metrics {
		m[d.Metric] = d
	}
	return m
}

func TestCompareShowsStagesAndTheLink(t *testing.T) {
	const mb = 1 << 20
	a := &Report{AvgSpeedMBps: 40, TotalBytes: 1 << 30, TotalFiles: 1,
		Stages:     map[string]StageStats{"net_wait": {BusyMs: 400, Bytes: 100 * mb, Parallel: 4}, "fsync": {BusyMs: 50, Parallel: 4}},
		Bottleneck: &Bottleneck{Stage: "net_wait", Confidence: "high"},
		Link:       &Link{Network: LinkCreated, FrequencyMHz: 5180}}
	b := &Report{AvgSpeedMBps: 12, TotalBytes: 1 << 30, TotalFiles: 1,
		Stages:     map[string]StageStats{"net_wait": {BusyMs: 800, Bytes: 100 * mb, Parallel: 4}, "tls": {BusyMs: 400, Bytes: 100 * mb, Parallel: 4}},
		Bottleneck: &Bottleneck{Stage: "tls", Confidence: "medium"},
		Link:       &Link{Network: LinkJoined, FrequencyMHz: 2437, OtherWifiMHz: 2412}}
	c := Compare(a, b)
	stages := metrics(c)
	if d := stages["stage net_wait"]; d.A != 1 || d.B != 2 || d.Better != "a" {
		t.Errorf("net_wait: %+v; want 1 ms/MB then 2, A better", d)
	}
	if d := stages["stage tls"]; d.A != 0 || d.B != 1 || d.Better != "" {
		t.Errorf("tls: %+v; want 0 then 1 ms/MB, neither better: A did not measure it", d)
	}
	text := FormatComparison(c)
	for _, want := range []string{"net_wait (high) -> tls (medium)", "created, 5180 MHz -> joined, 2437 MHz", "none -> 2412 MHz"} {
		if !strings.Contains(text, want) {
			t.Errorf("no %q in:\n%s", want, text)
		}
	}
}

// A resume moves less than a full transfer of the same file: each stage's time is compared per
// MB that went through the stages, or the resume looks better for having less to do.
func TestCompareStagesPerMegabyte(t *testing.T) {
	const mb = 1 << 20
	resumed := &Report{TotalBytes: 400 * mb, TotalFiles: 1, Stages: map[string]StageStats{
		"net_wait": {BusyMs: 34558.6, Bytes: 208 * mb, Parallel: 4},
		"fsync":    {BusyMs: 48, Parallel: 4}}}
	full := &Report{TotalBytes: 400 * mb, TotalFiles: 1, Stages: map[string]StageStats{
		"net_wait": {BusyMs: 47334.9, Bytes: 400 * mb, Parallel: 4},
		"fsync":    {BusyMs: 31.8, Parallel: 4}}}
	c := Compare(resumed, full)
	m := metrics(c)
	if d := m["stage net_wait"]; d.A != 41.54 || d.B != 29.58 || d.Better != "b" {
		t.Errorf("net_wait: %+v; want 41.54 then 29.58 ms/MB, the full transfer better", d)
	}
	if d := m["stage fsync"]; d.A != 0.06 || d.B != 0.02 || d.Better != "b" {
		t.Errorf("fsync: %+v; want 0.06 then 0.02 ms/MB", d)
	}
	if d := m["moved"]; d.A != 208*mb || d.B != 400*mb || d.Better != "" {
		t.Errorf("moved: %+v; want 208 MB then 400 MB, neither better", d)
	}
	if text := FormatComparison(c); c.SameTransfer || !strings.Contains(text, "41.54 ms/MB") {
		t.Errorf("a resume and a full transfer compared as the same amount of data:\n%s", text)
	}
}

func TestCompareReports(t *testing.T) {
	a := &Report{DurationSec: 10, AvgSpeedMBps: 50, PeakSpeedMBps: 60, MinSpeedMBps: 20, Retries: 4,
		TotalBytes: 500 << 20, TotalFiles: 2, PrimaryBottleneck: "NETWORK"}
	b := &Report{DurationSec: 5, AvgSpeedMBps: 100, PeakSpeedMBps: 60, MinSpeedMBps: 30, Retries: 0,
		TotalBytes: 500 << 20, TotalFiles: 2, PrimaryBottleneck: "STORAGE"}
	c := Compare(a, b)
	want := map[string]struct {
		pct    float64
		better string
	}{
		"duration":    {-50, "b"},
		"avg_speed":   {100, "b"},
		"peak_speed":  {0, ""},
		"min_speed":   {50, "b"},
		"retries":     {-100, "b"},
		"total_bytes": {0, ""},
	}
	for _, d := range c.Metrics {
		w, ok := want[d.Metric]
		if !ok {
			continue
		}
		if d.Pct != w.pct || d.Better != w.better {
			t.Errorf("%s: pct %v better %q; want %v %q", d.Metric, d.Pct, d.Better, w.pct, w.better)
		}
	}
	if !c.SameTransfer || c.BottleneckA != "NETWORK" || c.BottleneckB != "STORAGE" {
		t.Errorf("comparison header wrong: %+v", c)
	}
	text := FormatComparison(c)
	if !strings.Contains(text, "NETWORK -> STORAGE") || !strings.Contains(text, "+100.0%") {
		t.Errorf("formatted comparison incomplete:\n%s", text)
	}
}
