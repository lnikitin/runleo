package main

// bench BASE USERSFILE MODE CONC SECONDS [PID]
import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	mrand "math/rand"
	"net"
	"net/http"
	"net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type user struct {
	tok, cur, id string
	rev          int64
}
type reply struct {
	Cursor   string
	Accepted map[string]int64
	Items    []struct {
		Id  string
		Rev int64
	}
}

var base string
var client = &http.Client{Transport: &http.Transport{MaxIdleConnsPerHost: 10000, MaxConnsPerHost: 0}}

const key = "00000000000000000000000000000000"

func blob() string { b := make([]byte, 330); rand.Read(b); return base64.StdEncoding.EncodeToString(b) }

func post(u *user, cursor string, items []map[string]any) (reply, int) {
	if items == nil {
		items = []map[string]any{}
	}
	b, _ := json.Marshal(map[string]any{"protocol": 3, "key": key, "cursor": cursor, "items": items, "check": false})
	q, _ := http.NewRequest("POST", base+"/api/sync", bytes.NewReader(b))
	q.Header.Set("Authorization", "Bearer "+u.tok)
	q.Header.Set("Content-Type", "application/json")
	r, e := client.Do(q)
	if e != nil {
		return reply{}, 0
	}
	defer r.Body.Close()
	t, _ := io.ReadAll(r.Body)
	var x reply
	json.Unmarshal(t, &x)
	return x, r.StatusCode
}

func edit(u *user) int {
	r, s := post(u, u.cur, []map[string]any{{"id": u.id, "rev": u.rev, "data": blob()}})
	if s == 200 {
		u.cur, u.rev = r.Cursor, r.Accepted[u.id]
	}
	return s
}

func cpu(pid string) float64 { // seconds of the process and its children
	t := 0.0
	for _, p := range strings.Split(pid, ",") {
		b, e := os.ReadFile("/proc/" + p + "/stat")
		if e != nil {
			continue
		}
		f := strings.Fields(string(b[bytes.LastIndexByte(b, ')')+2:]))
		a, _ := strconv.ParseFloat(f[11], 64)
		c, _ := strconv.ParseFloat(f[12], 64)
		t += (a + c) / 100
	}
	return t
}
func rss(pid string) float64 {
	t := 0.0
	for _, p := range strings.Split(pid, ",") {
		b, _ := os.ReadFile("/proc/" + p + "/status")
		for _, l := range strings.Split(string(b), "\n") {
			if strings.HasPrefix(l, "VmRSS:") {
				v, _ := strconv.ParseFloat(strings.Fields(l)[1], 64)
				t += v / 1024
			}
		}
	}
	return t
}

func live(u *user) (net.Conn, *bufio.Reader) {
	h, _ := url.Parse(base)
	for {
		c, e := net.Dial("tcp", h.Host)
		if e != nil {
			time.Sleep(20 * time.Millisecond)
			continue
		}
		fmt.Fprintf(c, "GET /api/live?key=%s HTTP/1.1\r\nHost: %s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\nAuthorization: Bearer %s\r\n\r\n", key, h.Host, u.tok)
		r := bufio.NewReaderSize(c, 512)
		l, _ := r.ReadString('\n')
		if !strings.Contains(l, "101") {
			fmt.Println("live:", l)
			os.Exit(1)
		}
		for {
			l, _ = r.ReadString('\n')
			if l == "\r\n" {
				break
			}
		}
		return c, r
	}
}
func frame(r *bufio.Reader) string {
	a, e := r.ReadByte()
	if e != nil {
		return ""
	}
	_ = a
	n, _ := r.ReadByte()
	b := make([]byte, n&127)
	io.ReadFull(r, b)
	return string(b)
}
func show(name string, d []float64) {
	sort.Float64s(d)
	p := func(q float64) float64 { return d[int(q*float64(len(d)-1))] }
	fmt.Printf("%-14s n=%d  p50 %.1f ms  p95 %.1f ms  p99 %.1f ms  max %.1f ms\n", name, len(d), p(.5), p(.95), p(.99), p(1))
}

func main() {
	base = os.Args[1]
	t, _ := os.ReadFile(os.Args[2])
	mode := os.Args[3]
	conc, _ := strconv.Atoi(os.Args[4])
	secs, _ := strconv.ParseFloat(os.Args[5], 64)
	pid := ""
	if len(os.Args) > 6 {
		pid = os.Args[6]
	}
	var us []*user
	for _, l := range strings.Split(string(t), "\n") {
		f := strings.Fields(l)
		if len(f) == 4 {
			v, _ := strconv.ParseInt(f[3], 10, 64)
			us = append(us, &user{f[0], f[1], f[2], v})
		}
	}
	for _, u := range us { // where every account is now: whatever is new since the seeding
		r, s := post(u, u.cur, nil)
		if s != 200 {
			fmt.Println("status", s)
			os.Exit(1)
		}
		for _, i := range r.Items {
			if i.Id == u.id {
				u.rev = i.Rev
			}
		}
		u.cur = r.Cursor
	}
	if mode == "open" { // conc connections, kept for secs
		var wg sync.WaitGroup
		before, c0, t0 := rss(pid), cpu(pid), time.Now()
		sem := make(chan bool, 50)
		conns := make([]net.Conn, conc)
		for i := range conc {
			wg.Add(1)
			sem <- true
			go func() { defer wg.Done(); c, r := live(us[i%len(us)]); frame(r); conns[i] = c; <-sem }()
		}
		wg.Wait()
		fmt.Printf("%d connections in %.1f s, %.2f ms CPU each, memory %.0f -> %.0f MB\n", conc, time.Since(t0).Seconds(), (cpu(pid)-c0)*1000/float64(conc), before, rss(pid))
		c1 := cpu(pid)
		time.Sleep(time.Duration(secs * 1e9))
		fmt.Printf("silent: %.2f%% of a core\n", (cpu(pid)-c1)/secs*100)
		_ = conns
		return
	}
	if mode == "push" { // device A changes a task, device B has it
		var d, hear []float64
		for k := range conc {
			u := us[k%len(us)]
			_, r := live(u)
			frame(r)
			b := *u
			t0 := time.Now()
			go edit(u)
			frame(r)
			hear = append(hear, float64(time.Since(t0).Microseconds())/1000)
			x, _ := post(&b, b.cur, nil)
			if len(x.Items) != 1 {
				fmt.Println("items", len(x.Items))
			}
			d = append(d, float64(time.Since(t0).Microseconds())/1000)
			time.Sleep(30 * time.Millisecond)
		}
		show("told", hear)
		show("has it", d)
		return
	}
	rate, _ := strconv.ParseFloat(os.Getenv("RATE"), 64)
	var n, bad atomic.Int64
	var mu sync.Mutex
	var d []float64
	olds := map[*user]string{}
	if mode == "fetch" {
		for _, u := range us {
			olds[u] = u.cur
			edit(u)
		}
	}
	c0, t0 := cpu(pid), time.Now()
	stop := t0.Add(time.Duration(secs * 1e9))
	var wg sync.WaitGroup
	for w := range conc {
		wg.Add(1)
		go func() {
			defer wg.Done()
			var own []float64
			part := len(us) / conc
			mine := us[w*part : w*part+part]
			for k := 0; time.Now().Before(stop); k++ {
				if rate > 0 {
					time.Sleep(time.Duration(mrand.ExpFloat64() * float64(conc) / rate * 1e9))
				}
				u := mine[k%part]
				a := time.Now()
				var s int
				switch mode {
				case "edit":
					s = edit(u)
				case "fetch":
					_, s = post(u, olds[u], nil)
				case "all":
					_, s = post(u, "", nil)
				default:
					_, s = post(u, u.cur, nil)
				}
				if s == 200 {
					n.Add(1)
				} else {
					bad.Add(1)
				}
				own = append(own, float64(time.Since(a).Microseconds())/1000)
			}
			mu.Lock()
			d = append(d, own...)
			mu.Unlock()
		}()
	}
	wg.Wait()
	el := time.Since(t0).Seconds()
	fmt.Printf("%s x%d: %.0f/s, refused %d, server CPU %.2f ms per request (%.0f%% of a core), memory %.0f MB\n", mode, conc, float64(n.Load())/el, bad.Load(), (cpu(pid)-c0)*1000/float64(n.Load()), (cpu(pid)-c0)/el*100, rss(pid))
	show(mode, d)
}
