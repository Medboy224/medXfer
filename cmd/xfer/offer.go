package main

// The CLI side of the transfer protocol v1 (bible §8.3, WP-4.3): one offer for a file, several
// files or a folder, and the progress shown in the terminal.

import (
	"context"
	"fmt"
	"sync"

	"github.com/Medboy224/medXfer/pkg/api"
	"github.com/Medboy224/medXfer/pkg/diag"
	"github.com/Medboy224/medXfer/pkg/engine"
	"github.com/Medboy224/medXfer/pkg/protocol"
	"github.com/Medboy224/medXfer/pkg/securechan"
	"github.com/Medboy224/medXfer/pkg/transfer"
	"github.com/Medboy224/medXfer/pkg/ui"
)

// offerSummary is how the terminal names an offer: a file, or a folder with its count.
func offerSummary(o protocol.Offer) string {
	if len(o.Items) == 1 {
		return fmt.Sprintf("%s (%.2f MB)", o.Items[0].Path, float64(o.TotalBytes)/(1<<20))
	}
	return fmt.Sprintf("'%s' (%d files, %.2f MB)", o.Root, len(o.Items), float64(o.TotalBytes)/(1<<20))
}

// checkSpace refuses an offer that does not fit in outDir, before its first byte (STO-07,
// decision D9 of the J4b plan). What a resume finds there, for this device (cfg.Identity) and
// this sender (cfg.Expected), is not needed again.
func checkSpace(outDir string, offer protocol.Offer, cfg securechan.Config) error {
	rx := transfer.NewReceiver(outDir, nil)
	rx.SenderKey, rx.Device = cfg.Expected, cfg.Identity
	space, err := rx.CheckSpace(offer)
	if err != nil {
		return err
	}
	return space.Err()
}

// diskResume holds the resume of a transfer paused on a full disk, until the user presses
// Enter (STO-07).
var diskResume struct {
	mu sync.Mutex
	f  func()
}

// takeDiskResume returns the resume waiting for the user, once; nil if none.
func takeDiskResume() func() {
	diskResume.mu.Lock()
	defer diskResume.mu.Unlock()
	f := diskResume.f
	diskResume.f = nil
	return f
}

// cliEvents shows a transfer in the terminal: one progress bar for the whole offer, and the
// items that fail or are skipped. It keeps the transfer's measures for its report, as the
// daemon does (DEV-05).
type cliEvents struct {
	*diag.TransferSessionTracker // the samples and the time of each stage (DEV-03)

	mu       sync.Mutex
	bar      *ui.ProgressBar
	sender   bool
	cancel   context.CancelFunc // sender: called once the receiver is done
	resume   func()             // receiver: goes on after a full disk
	finished bool
	partial  bool // sender: the receiver did not take every file
}

func newCLIEvents(sender bool, cancel context.CancelFunc, offer protocol.Offer) *cliEvents {
	return &cliEvents{TransferSessionTracker: diag.NewTransferSessionTracker(offer.Root, len(offer.Items), offer.TotalBytes),
		bar: ui.NewProgressBar(), sender: sender, cancel: cancel}
}

// sendOutcome is how a send ended, for its report: failed when serving failed.
func (e *cliEvents) sendOutcome(failed bool) string {
	e.mu.Lock()
	defer e.mu.Unlock()
	switch {
	case e.finished && !e.partial:
		return diag.OutcomeCompleted
	case e.finished || failed:
		return diag.OutcomeFailed
	}
	return diag.OutcomeCanceled
}

// saveReport closes the transfer's measures and saves its report where `xfer report` reads
// it, without names or addresses (DEV-05).
func (e *cliEvents) saveReport(outcome string) {
	e.Finish(outcome)
	if path, err := api.SaveReport(e.GenerateReport(diag.ReportOptions{})); err != nil {
		fmt.Printf("[!] The transfer report was not saved: %v\n", err)
	} else {
		fmt.Printf("[*] Transfer report: %s (xfer report show)\n", path)
	}
}

// tookAll reports whether the receiver said it took every file (sender side).
func (e *cliEvents) tookAll() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.finished && !e.partial
}

func (e *cliEvents) OnProgress(p transfer.Progress) {
	var percent float64
	if p.Total > 0 {
		percent = 100 * float64(p.Bytes) / float64(p.Total)
	}
	e.RecordSample(engine.TransferStats{BytesTransferred: p.Bytes, SessionBytes: p.Moved, TotalBytes: p.Total,
		SpeedMBps: p.SpeedMBps, ActiveStreams: p.Streams, ProgressPercent: percent}, percent)
	e.mu.Lock()
	defer e.mu.Unlock()
	if p.Finished && !p.Partial {
		p.Bytes = p.Total // a resume or a file already there: the receiver has everything
	}
	if e.bar != nil {
		e.bar.Render(p.Bytes, p.Total, p.SpeedMBps)
	}
	// The sender is done when the receiver says so (DONE): not when every chunk was served,
	// which a resume or a skip never reaches (#33), nor while the receiver writes (#44).
	if e.sender && !e.finished && p.Finished {
		e.finished, e.partial = true, p.Partial
		e.finish()
		if p.Partial {
			fmt.Println("\n[*] Transfer ended: the receiver did not take every file.")
		} else {
			fmt.Println("\n[+] Transfer completed.")
		}
		e.printLimiting()
		if e.cancel != nil {
			e.cancel()
		}
	}
}

// OnItem, as OnDiskFull, holds e.mu: its lines never cut the progress bar's (#156).
func (e *cliEvents) OnItem(ev transfer.ItemEvent) {
	e.mu.Lock()
	defer e.mu.Unlock()
	switch ev.State {
	case transfer.ItemFailed:
		fmt.Printf("\n[-] '%s' failed: %v\n", ev.Path, ev.Err)
	case transfer.ItemSkipped:
		fmt.Printf("\n[*] '%s' skipped.\n", ev.Path)
	}
}

// OnDiskFull: the receiver paused itself on a full disk, keeping its partial files (STO-07).
// The user frees some space and presses Enter.
func (e *cliEvents) OnDiskFull(err error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	fmt.Printf("\n[!] The disk is full (%v): transfer paused, what was received is kept.\n", err)
	fmt.Println("[!] Free some space, then press Enter to resume. Ctrl+C stops; the transfer resumes later where it stopped.")
	if e.resume != nil {
		diskResume.mu.Lock()
		diskResume.f = e.resume
		diskResume.mu.Unlock()
	}
}

// finish ends the progress bar. Called with e.mu held.
func (e *cliEvents) finish() {
	if e.bar != nil {
		e.bar.Finish()
		e.bar = nil
	}
}

// printLimiting names the stage that limited this side of the transfer (DEV-04).
func (e *cliEvents) printLimiting() {
	if _, b := e.Live(); b.Stage != "" {
		fmt.Printf("[*] Limiting stage on this device: %s (%s confidence)\n", b.Stage, b.Confidence)
	}
}

// done ends the display of a receiver's transfer.
func (e *cliEvents) done() {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.finish()
}
