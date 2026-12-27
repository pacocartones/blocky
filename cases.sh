# Prints one "case<TAB>result" line per case, from a real blocky process; then the mutants of the fix, where the code has it.
mkdir -p pc_e2e && cat > pc_e2e/main.go <<'EOF'
package main

import (
	"context"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/miekg/dns"
)

const addr = "127.0.0.1:5553"

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func ask(name string, qtype uint16, from string) *dns.Msg {
	m := new(dns.Msg)
	m.SetQuestion(dns.Fqdn(name), qtype)
	c := &dns.Client{Net: "tcp", Timeout: 5 * time.Second}
	if from != "" {
		c.Dialer = &net.Dialer{LocalAddr: &net.TCPAddr{IP: net.ParseIP(from)}, Timeout: 5 * time.Second}
	}
	r, _, err := c.Exchange(m, addr)
	if err != nil {
		return nil
	}
	return r
}

func ptr(ip string) []string {
	rev, _ := dns.ReverseAddr(ip)
	r := ask(rev, dns.TypePTR, "")
	if r == nil {
		return []string{"error"}
	}
	out := []string{}
	for _, a := range r.Answer {
		out = append(out, strings.TrimSuffix(a.(*dns.PTR).Ptr, "."))
	}
	if len(out) == 0 {
		return []string{dns.RcodeToString[r.Rcode]}
	}
	return out
}

// the different answers of 30 PTR queries
func ptrs(ip string) string {
	seen := map[string]bool{}
	for range 30 {
		seen[strings.Join(ptr(ip), " ")] = true
	}
	out := []string{}
	for k := range seen {
		out = append(out, "["+k+"]")
	}
	sort.Strings(out)
	return strings.Join(out, " or ")
}

func forward(name string, t uint16) string {
	r := ask(name, t, "")
	if r == nil || len(r.Answer) == 0 {
		return "none"
	}
	f := strings.Fields(r.Answer[0].String())
	return f[len(f)-1]
}

func blocked(from string) bool {
	r := ask("ads.example", dns.TypeA, from)
	return r != nil && len(r.Answer) == 1 && strings.HasSuffix(r.Answer[0].String(), "\t0.0.0.0")
}

func names(prefix string, n int) []string {
	out := []string{}
	for i := range n {
		out = append(out, fmt.Sprintf("%s%03d.proxy.example.lan", prefix, i))
	}
	return out
}

func show(c, r string) { fmt.Printf("%s\t%s\n", c, r) }

func main() {
	tmp, err := os.MkdirTemp("", "e2e")
	must(err)
	defer os.RemoveAll(tmp)
	logs := filepath.Join(tmp, "logs")
	must(os.Mkdir(logs, 0o755))

	srv := &dns.Server{Addr: "127.0.0.1:5554", Net: "udp", Handler: dns.HandlerFunc(func(w dns.ResponseWriter, q *dns.Msg) {
		m := new(dns.Msg)
		m.SetReply(q)
		if q.Question[0].Qtype == dns.TypeA {
			rr, _ := dns.NewRR(q.Question[0].Name + " 60 IN A 192.0.2.1")
			m.Answer = append(m.Answer, rr)
		}
		_ = w.WriteMsg(m)
	})}
	go func() { _ = srv.ListenAndServe() }()

	label := func(c string) string { return strings.Repeat(c, 63) }
	long := label("a") + "." + label("b") + "." + label("c") + "." // 192
	hosts := []string{
		"192.168.178.10 nas.lan nas", "192.168.178.10 media.lan",
		"192.168.178.20 tv.lan", "192.168.178.21 tv.lan",
		"192.168.178.30 scan.lan files", "192.168.178.31 store.lan files",
		"192.168.178.40 dual.lan", "fd00::40 dual.lan",
		"192.168.178.50 " + strings.Join(names("one", 150), " "),
		"192.168.178.60 " + strings.Join(names("cross", 99), " "),
		"192.168.178.60 " + strings.Join([]string{"x1.lan", "x2.lan", "x3.lan"}, " "),
		"192.168.178.70 a.lan b.lan", "192.168.178.71 b.lan", "192.168.178.71 a.lan",
		"127.0.0.60 old-media.lan", "127.0.0.61 old-media.lan",
		"127.0.0.62 gate.lan alias-media.lan", "127.0.0.63 door.lan alias-media.lan",
		"127.0.0.70 " + long + strings.Repeat("d", 48),       // 240: the longest valid one
		"127.0.0.71 " + long + strings.Repeat("e", 50) + "x", // 243
		"127.0.0.72 " + long + strings.Repeat("e", 50) + "y",
	}
	for i := range 20 {
		hosts = append(hosts, fmt.Sprintf("127.0.0.%d box%d.lan", 20+i, i), fmt.Sprintf("127.0.0.%d media%d.lan", 20+i, i))
	}
	for _, n := range names("web", 15) {
		hosts = append(hosts, "127.0.0.80 "+n)
	}
	for i := range 300 {
		hosts = append(hosts, fmt.Sprintf("0.0.0.0 ads%d.example.com", i))
	}
	hostsFile := filepath.Join(tmp, "hosts")
	must(os.WriteFile(hostsFile, []byte(strings.Join(hosts, "\n")+"\n"), 0o644))
	conf := filepath.Join(tmp, "config.yml")
	must(os.WriteFile(conf, []byte(`
upstreams:
  init:
    strategy: fast
  groups:
    default: ["127.0.0.1:5554"]
hostsFile:
  sources: ["`+hostsFile+`"]
blocking:
  denylists:
    ads: ["ads.example\n"]
  clientGroupsBlock:
    "*media*": [ads]
queryLog:
  type: csv-client
  target: `+logs+`
ports:
  dns: `+addr+`
`), 0o644))

	bin := filepath.Join(tmp, "blocky")
	build := exec.Command("go", "build", "-o", bin, ".")
	build.Stderr = os.Stderr
	must(build.Run())
	out, err := os.Create(filepath.Join(tmp, "out"))
	must(err)
	ctx, stop := context.WithCancel(context.Background())
	defer stop()
	cmd := exec.CommandContext(ctx, bin, "--config", conf)
	cmd.Stdout, cmd.Stderr = out, out
	must(cmd.Start())
	ready := false
	for range 100 {
		if forward("nas.lan", dns.TypeA) == "192.168.178.10" {
			ready = true
			break
		}
		time.Sleep(200 * time.Millisecond)
	}
	if !ready {
		b, _ := os.ReadFile(out.Name())
		fmt.Fprintln(os.Stderr, string(b))
		panic("blocky did not start")
	}

	show("PTR of an IP on two lines, 30 times", ptrs("192.168.178.10"))
	n := 0
	for i := range 20 {
		if blocked(fmt.Sprintf("127.0.0.%d", 20+i)) {
			n++
		}
	}
	res := "some"
	if n == 20 {
		res = "all"
	} else if n == 0 {
		res = "none"
	}
	show("20 clients whose second line is in a blocking group: blocked", res)
	show("host name on two IPs: A", forward("tv.lan", dns.TypeA))
	show("host name on two IPs: PTR of the first", ptrs("192.168.178.20"))
	show("host name on two IPs: PTR of the second", ptrs("192.168.178.21"))
	show("alias on two IPs: A", forward("files", dns.TypeA))
	show("alias on two IPs: PTR of the first", ptrs("192.168.178.30"))
	show("alias on two IPs: PTR of the second", ptrs("192.168.178.31"))
	show("client whose host name moved to another IP: in the group of that name", fmt.Sprint(blocked("127.0.0.60")))
	show("client that now has that host name: in the group", fmt.Sprint(blocked("127.0.0.61")))
	show("client whose alias moved to another IP: in the group of that alias", fmt.Sprint(blocked("127.0.0.62")))
	show("client that now has that alias: in the group", fmt.Sprint(blocked("127.0.0.63")))
	show("one name with an IPv4 and an IPv6 line: PTR of each", ptrs("192.168.178.40")+" "+ptrs("fd00::40"))
	rev, _ := dns.ReverseAddr("192.168.178.70")
	show("IP whose names all moved: PTR", ptrs("192.168.178.70"))
	soa := "error"
	if r := ask(rev, dns.TypeSOA, ""); r != nil {
		soa = dns.RcodeToString[r.Rcode]
	}
	show("IP whose names all moved: SOA at its reverse name", soa)
	show("one line with 150 names: PTR answers", fmt.Sprint(len(ptr("192.168.178.50"))))
	show("99 names on one line, then a line with 3: PTR answers, 30 times", counts("192.168.178.60"))
	show("block list with 300 names on 0.0.0.0: PTR answers", fmt.Sprint(len(ptr("0.0.0.0"))))

	clients := []string{"70", "71", "72", "80"}
	for _, c := range clients {
		ask("log.example", dns.TypeA, "127.0.0."+c)
	}
	time.Sleep(3 * time.Second)
	files, err := os.ReadDir(logs)
	must(err)
	perClient := map[string]string{}
	for _, f := range files {
		b, _ := os.ReadFile(filepath.Join(logs, f.Name()))
		for _, c := range clients {
			if strings.Contains(string(b), "\t127.0.0."+c+"\t") {
				perClient[c] += f.Name()
			}
		}
	}
	whole := strings.ReplaceAll(long, ".", "_") + strings.Repeat("d", 48) + ".log"
	show("csv-client, name of 240 bytes: file has the whole name", fmt.Sprint(strings.HasSuffix(perClient["70"], whole)))
	logged := func(c string) string {
		if perClient[c] == "" {
			return "no log"
		}
		return "logged"
	}
	same := "different files"
	if perClient["71"] == "" {
		same = "no file"
	} else if perClient["71"] == perClient["72"] {
		same = "ONE file"
	}
	show("csv-client, two names of 243 bytes that differ at the end", logged("71")+", "+logged("72")+", "+same)
	show("csv-client, client on 15 lines", logged("80"))
}

func counts(ip string) string {
	seen := map[int]bool{}
	for range 30 {
		seen[len(ptr(ip))] = true
	}
	out := []int{}
	for k := range seen {
		out = append(out, k)
	}
	sort.Ints(out)
	return fmt.Sprint(out)
}
EOF
go run ./pc_e2e
rm -rf pc_e2e
if grep -q indexReverseNames resolver/hosts_file_resolver.go; then
  H=resolver/hosts_file_resolver.go; W=querylog/file_writer.go
  mutant() { # name, file, from, to
    cp "$2" /tmp/keep.go
    python3 -c 'import sys
p, a, b = sys.argv[1:]
s = open(p).read()
assert s.count(a) == 1, (a, s.count(a))
open(p, "w").write(s.replace(a, b))' "$2" "$3" "$4"
    if out=$(go test -count=1 ./resolver ./querylog -run TestResolver '-ginkgo.focus=HostsFileResolver|ClientResolver|FileWriter' 2>&1); then r=SURVIVED
    elif grep -q 'build failed' <<<"$out"; then r="does not build"
    else r="killed: $( (grep -oE '\[FAIL\].*' <<<"$out" || true) | sed 's/\x1b\[[0-9;]*m//g' | sort -u | cut -c1-200 | head -4 | paste -sd'|')"; fi
    cp /tmp/keep.go "$2"
    printf 'mutant %s\t%s\n' "$1" "$r"
  }
  mutant 'no forward check' $H 'data.getIP(name).Equal(ip)' 'data.getIP(name) != nil'
  mutant 'no unique check' $H ' && !slices.Contains(names, name)' ''
  mutant 'no limit' $H 'if len(names) == maxReverseNames {' 'if len(names) == -1 {'
  mutant 'limit 101' $H 'if len(names) == maxReverseNames {' 'if len(names) == maxReverseNames+1 {'
  mutant 'empty address stays' $H 'delete(d.reverseNames, key)' 'd.reverseNames[key] = names'
  mutant 'always IPv4 data' $H 'data = d.v6' '_ = d.v6'
  mutant 'aliases have no arpa ancestors' $H 'addArpaAncestors(d.arpaNames, alias)' '_ = alias'
  mutant 'file name limit 254' $W 'len(fileName) <= maxFileNameLength' 'len(fileName) < maxFileNameLength'
  mutant 'no hash' $W 'sha256.Sum256([]byte(clientPrefix))' 'sha256.Sum256(nil)'
fi
