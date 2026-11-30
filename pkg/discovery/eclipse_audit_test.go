package discovery

import (
	"context"
	"fmt"
	"net"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// M-14: an instance name is no identity. A device announcing a trusted device's name, with its
// tags, from a lower address of the same network took its place in the list: the trusted
// device was out of reach. Each address is now an entry of its own (decision of 30 November).
func TestSpoofedNameHidesNoDevice(t *testing.T) {
	t.Cleanup(func() { _ = SetNetworkInfo(nil) })
	if err := SetNetworkInfo([]NetworkInterface{{Name: "wlan0", Addrs: []string{"192.0.2.1/24"}}}); err != nil {
		t.Fatal(err)
	}
	real, spoof := net.IPv4(192, 0, 2, 50), net.IPv4(192, 0, 2, 10)
	tags := []string{"aaaaaaaaaaaaa"}
	seen := fixedDiscoverer{
		{Instance: "medXfer-ab12", IP: real, Port: 18887, Role: "node", Via: "mdns", Tags: tags},
		{Instance: "medXfer-ab12", IP: spoof, Port: 18887, Role: "node", Via: "mdns", Tags: tags},
		{Instance: "medXfer-ab12", IP: real, Port: 18887, Role: "node", Via: "beacon", Tags: tags},
	}
	got := browseAll(context.Background(), []Discoverer{seen}, time.Second)
	var at []string
	for _, f := range got {
		if len(f.Paths) != 1 || f.Paths[0].IP != f.IP.String() || !slices.Equal(f.Tags, tags) {
			t.Fatalf("entry %+v: want its own address as its only path, with its tags", f)
		}
		at = append(at, f.IP.String())
	}
	slices.Sort(at)
	if !slices.Equal(at, []string{"192.0.2.10", "192.0.2.50"}) {
		t.Fatalf("browsed at %v, want both 192.0.2.10 and 192.0.2.50", at)
	}
}

// M-5: an instance name comes from anyone on the network, and xfer prints it as is. Only the
// form of a DNS label passes: no terminal escape, no bidi control, nothing that reads
// "Laptop (trusted)" in a list.
func TestUnsafeInstanceNamesAreLeftOut(t *testing.T) {
	t.Cleanup(func() { _ = SetNetworkInfo(nil) })
	if err := SetNetworkInfo([]NetworkInterface{{Name: "wlan0", Addrs: []string{"192.0.2.1/24"}}}); err != nil {
		t.Fatal(err)
	}
	var seen fixedDiscoverer
	for i, name := range []string{"Laptop (trusted)", "medXfer-\x1b[2J", "medXfer-\u202eab", "medXfer\nab", strings.Repeat("a", 64)} {
		seen = append(seen, Found{Instance: name, IP: net.IPv4(192, 0, 2, byte(10+i)), Port: 18887, Via: "beacon"})
	}
	seen = append(seen, Found{Instance: "medXfer-ab12", IP: net.IPv4(192, 0, 2, 99), Port: 18887, Via: "beacon"})
	got := browseAll(context.Background(), []Discoverer{seen}, time.Second)
	if len(got) != 1 || got[0].Instance != "medXfer-ab12" {
		t.Fatalf("browsed %+v, want medXfer-ab12 alone", got)
	}
}

// M-14: what one browse keeps is bounded. A device's repeated beacon counts once, and one
// address gives a few names at most: a flood of beacons grew the list without end.
func TestBeaconFloodIsBounded(t *testing.T) {
	port := freeUDPPort(t)
	b := beaconDiscoverer{port: port}
	results := make(chan []Found, 1)
	go func() {
		found, _ := b.Browse(context.Background(), time.Second)
		results <- found
	}()
	time.Sleep(100 * time.Millisecond) // Browse listens
	c, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: port})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	for i := range 600 {
		name := "medXfer-ab12" // the same beacon, again and again
		if i%2 == 1 {
			name = fmt.Sprintf("medXfer-%04x", i) // a new name each time
		}
		_, _ = fmt.Fprintf(c, `{"v":1,"r":"node","n":%q,"p":18887}`, name)
		if i%50 == 49 {
			time.Sleep(5 * time.Millisecond) // the reader keeps up: nothing is lost on the loopback
		}
	}
	found := <-results
	if len(found) > 4 {
		t.Fatalf("one address gave %d sightings, want 4 at most", len(found))
	}
	if !slices.ContainsFunc(found, func(f Found) bool { return f.Instance == "medXfer-ab12" }) {
		t.Fatalf("the device's own beacon is lost: %+v", found)
	}
}

// An mDNS answer names its address itself: four answers naming a device's address must not
// make its own answer dropped. Only the beacons, whose address is their packet's, are bounded
// by it.
func TestMDNSAnswersAreNotBoundByTheAddressTheyName(t *testing.T) {
	device := net.IPv4(192, 0, 2, 50)
	var mdns sightings
	for i := range 5 {
		mdns.add(Found{Instance: fmt.Sprintf("medXfer-%04x", i), IP: device, Port: 18887, Via: "mdns"})
	}
	mdns.add(Found{Instance: "medXfer-ab12", IP: device, Port: 18887, Via: "mdns"})
	if !slices.ContainsFunc(mdns.list, func(f Found) bool { return f.Instance == "medXfer-ab12" }) {
		t.Fatalf("the device's own answer is dropped: %+v", mdns.list)
	}
}

// M-14: the beacons heard while looking for a pairing code start one probe per address.
// Each beacon started a goroutine and a connection: a flood of them, as many.
func TestHeardBeaconsProbeEachAddressOnce(t *testing.T) {
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	var probes atomic.Int32
	release := make(chan struct{})
	done := make(chan struct{})
	go func() {
		heardCodes(ctx, conn, func(string) {
			probes.Add(1)
			<-release
		})
		close(done)
	}()
	c, err := net.DialUDP("udp4", nil, conn.LocalAddr().(*net.UDPAddr))
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	for range 300 {
		_, _ = c.Write([]byte(`{"v":1,"r":"sender","n":"medXfer-ab12","p":18887}`))
	}
	time.Sleep(300 * time.Millisecond)
	n := probes.Load()
	close(release)
	cancel()
	<-done
	if n != 1 {
		t.Fatalf("%d probes for one device's beacons, want 1", n)
	}
}
