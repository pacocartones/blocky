#!/bin/bash
# Both case files of the earlier runs, one after the other.
(
# Prints "case<TAB>result": the built server with each form of ports.*, all at once.
set -u
{ CGO_ENABLED=0 go build -tags static -o /tmp/blk . && CGO_ENABLED=1 go build -o /tmp/blk-cgo . ; } >/tmp/build.log 2>&1 || { tail -5 /tmp/build.log; exit 1; }
sudo ip link add dum0 type dummy 2>/dev/null; sudo ip link set dum0 up; sudo ip -6 addr add fe80::77/64 dev dum0 nodad 2>/dev/null
W=$(mktemp -d); i=0; names=()
# Each case runs twice: the static build (as Dockerfile and goreleaser) and a cgo build.
add() { bin=/tmp/blk; add1 "static, $1" "$2"; bin=/tmp/blk-cgo; add1 "cgo, $1" "$2"; }
# add1 NAME CONFIG : @A @B @C are ports of the case, @D its DNS port
add1() {
  i=$((i+1)); bins[$i]=$bin; local b=$((20000+i*10)) d=$W/$i; mkdir -p "$d"; names[$i]=$1
  printf '%b\n' "$2" | sed "s/@A/$((b+1))/g;s/@B/$((b+2))/g;s/@C/$((b+3))/g;s/@D/$((b+4))/g" >"$d/c.yml"
  printf 'upstreams:\n  init:\n    strategy: fast\n  groups:\n    default: [127.0.0.1:1]\n' >>"$d/c.yml"
}
P='ports:\n  dns: @D\n'
add 'http: one port'                        "$P  http: @A"
add 'http: 127.0.0.1:A'                     "$P  http: 127.0.0.1:@A"
add 'http: A,B'                             "$P  http: @A,@B"
add 'http: [A, B] list'                     "$P  http: [@A, @B]"
add 'http: block list'                      "$P  http:\n    - @A\n    - 127.0.0.1:@B"
add 'http: A, B'                            "$P  http: @A, @B"
add 'http: A , B'                           "$P  http: @A , @B"
add 'http: A,  B,<tab>C'                    "$P  http: \"@A,  @B,\\\\t@C\""
add 'http: A, on the next line B'           "$P  http: @A,\n    @B"
add 'http: 127.0.0.1:A, 127.0.0.1:B'        "$P  http: 127.0.0.1:@A, 127.0.0.1:@B"
add 'http: [::1]:A, 127.0.0.1:B'            "$P  http: \"[::1]:@A, 127.0.0.1:@B\""
add 'http: 127.0.0.1:A, [fe80::77%dum0]:B'  "$P  http: \"127.0.0.1:@A, [fe80::77%dum0]:@B\""
add 'http: localhost:A, localhost:B'        "$P  http: localhost:@A, localhost:@B"
add 'http: [A, " B"] list'                  "$P  http: [@A, \" @B\"]"
add 'http: " A"'                            "$P  http: \" @A\""
add 'dns: A, B'                             "ports:\n  dns: @A, @B"
add 'dns: 127.0.0.1:A, [::1]:B'             "ports:\n  dns: \"127.0.0.1:@A, [::1]:@B\""
add 'dns: A , B'                            "ports:\n  dns: @A , @B"
add 'dns: A, B with freeBind'               "ports:\n  freeBind: true\n  dns: @A, @B"
add 'https: A, B'                           "$P  https: @A, @B"
add 'https: A, B with http3'                "$P  https: @A, @B\nhttp3:\n  enable: true"
add 'tls: A, B'                             "$P  tls: @A, @B"
add 'httpPort (deprecated): A, B'           "port: @D\nhttpPort: @A, @B"
add 'http: A, (comma at the end)'           "$P  http: @A,"
add 'http: "A, " (comma, space)'            "$P  http: \"@A, \""
add 'http: A, ,B'                           "$P  http: @A, ,@B"
add 'http: "" '                             "$P  http: \"\""
add 'http: " "'                             "$P  http: \" \""
add 'http: (null)'                          "$P  http:"
add 'dns: ""'                               "ports:\n  dns: \"\""
add 'http: "A, :"'                          "$P  http: \"@A, :\""
add 'http: "A, 127.0.0.1: "'                "$P  http: \"@A, 127.0.0.1: \""
add 'https: "A, :"'                         "$P  https: \"@A, :\""
add 'http: A,:'                             "$P  http: \"@A,:\""
add 'http: block text A, B'                 "$P  http: |\n    @A, @B"
add 'http: A, 0'                            "$P  http: @A, 0"
add 'http: A,0'                             "$P  http: @A,0"
add 'http: abc'                             "$P  http: abc"
add 'http: A, abc'                          "$P  http: @A, abc"
add 'http: A, 99999'                        "$P  http: @A, 99999"
add 'http: A B (space, no comma)'           "$P  http: @A @B"
add 'http: "127.0.0.1: A"'                  "$P  http: \"127.0.0.1: @A\""
add 'http: A, 127.0.0.1'                    "$P  http: @A, 127.0.0.1"
# the twin in clientGroupsBlock: which answer does the second client get for a denied name
G='log:\n  level: info\nports:\n  dns: 127.0.0.1:@D\nblocking:\n  denylists:\n    ads:\n      - |\n        denied.test\n  clientGroupsBlock:\n'
add 'clientGroupsBlock "10.9.9.9,127.0.0.1"'  "$G    \"10.9.9.9,127.0.0.1\": [ads]"
add 'clientGroupsBlock "10.9.9.9, 127.0.0.1"' "$G    \"10.9.9.9, 127.0.0.1\": [ads]"
for n in $(seq $i); do (cd "$W/$n"; exec "${bins[$n]}" serve -c "$W/$n/c.yml" >"$W/$n/log" 2>&1) & pids[$n]=$!; done
sleep 12
show() { b=$((20000+$1*10)); sed -E "s/\b$((b+1))\b/A/g;s/\b$((b+2))\b/B/g;s/\b$((b+3))\b/C/g;s/\b$((b+4))\b/D/g;s/\x1b\[[0-9;]*m//g"; }
SS=$(sudo ss -Hltnup)
for n in $(seq $i); do
  p=${pids[$n]}; c="$W/$n/c.yml"
  v=$(/tmp/blk validate -c "$c" 2>&1 | grep -q 'Configuration is valid' && echo valid || echo refused)
  if kill -0 "$p" 2>/dev/null; then
    l=$(grep "pid=$p," <<<"$SS" | awk '{print $1" "$5}' | show "$n" | sed -E 's/:[0-9]{4,5}$/:random/' | sort | paste -sd';')
    r="runs; $l"
    s=$(/tmp/blk blocking status -c "$c" 2>&1 | grep -q 'blocking enabled' && echo answers || echo 'no answer'); r="$r; blocking status: $s"
    case "${names[$n]}" in *clientGroups*) r="denied.test: $(dig +short +tries=1 +time=2 -p $((20000+n*10+4)) @127.0.0.1 denied.test 2>&1 | head -1)";; esac
  else
    wait "$p"; x=$?
    r="stops, exit $x, $(grep -c 'could not bind' "$W/$n/log") bind warnings: $(grep -v '^Usage\|^$\|^ ' "$W/$n/log" | tail -1 | show "$n" | sed -E 's/^\[[^]]*\] *//' | cut -c1-230)"
  fi
  printf '%s\t%s\n' "${names[$n]}" "validate: $v; $r"
done
kill "${pids[@]}" 2>/dev/null; wait 2>/dev/null; rm -rf "$W"; exit 0
)
(
# Prints "case<TAB>result": the built server with each form of ports.*, all at once.
set -u
{ CGO_ENABLED=0 go build -tags static -o /tmp/blk . && CGO_ENABLED=1 go build -o /tmp/blk-cgo . ; } >/tmp/build.log 2>&1 || { tail -5 /tmp/build.log; exit 1; }
sudo ip link add dum0 type dummy 2>/dev/null; sudo ip link set dum0 up; sudo ip -6 addr add fe80::77/64 dev dum0 nodad 2>/dev/null
W=$(mktemp -d); i=0; names=()
# Each case runs twice: the static build (as Dockerfile and goreleaser) and a cgo build.
add() { bin=/tmp/blk; add1 "static, $1" "$2"; bin=/tmp/blk-cgo; add1 "cgo, $1" "$2"; }
# add1 NAME CONFIG : @A @B @C are ports of the case, @D its DNS port
add1() {
  i=$((i+1)); bins[$i]=$bin; local b=$((20000+i*10)) d=$W/$i; mkdir -p "$d"; names[$i]=$1
  printf '%b\n' "$2" | sed "s/@A/$((b+1))/g;s/@B/$((b+2))/g;s/@C/$((b+3))/g;s/@D/$((b+4))/g" >"$d/c.yml"
  printf 'upstreams:\n  init:\n    strategy: fast\n  groups:\n    default: [127.0.0.1:1]\n' >>"$d/c.yml"
}
P='ports:\n  dns: @D\n'
add 'issue form, port: "127.0.0.1:A, [::1]:B"'  "port: \"127.0.0.1:@A, [::1]:@B\""
add 'httpsPort (deprecated): A, B'          "port: @D\nhttpsPort: @A, @B"
add 'tlsPort (deprecated): A, B'            "port: @D\ntlsPort: @A, @B"
add 'tls: 127.0.0.1:A, 127.0.0.1:B'         "$P  tls: 127.0.0.1:@A, 127.0.0.1:@B"
add 'https: 127.0.0.1:A, 127.0.0.1:B'       "$P  https: 127.0.0.1:@A, 127.0.0.1:@B"
add 'dns: 127.0.0.1:A, 127.0.0.1:B'         "ports:\n  dns: 127.0.0.1:@A, 127.0.0.1:@B"
add 'dns: "A, "'                            "ports:\n  dns: \"@A, \""
add 'dns: "A, :"'                           "ports:\n  dns: \"@A, :\""
add 'tls: "A, "'                            "$P  tls: \"@A, \""
add 'tls: "A, :"'                           "$P  tls: \"@A, :\""
add 'dns: " :" first'                       "ports:\n  dns: \" :\""
add 'http: " 127.0.0.1:" first'             "$P  http: \" 127.0.0.1:\""
add 'https: " :" first'                     "$P  https: \" :\""
add 'https: " " first'                      "$P  https: \" \""
add 'http: unquoted 127.0.0.1: A'           "$P  http: 127.0.0.1: @A"
add 'http: block list, unquoted 127.0.0.1: A' "$P  http:\n    - 127.0.0.1: @A"
add 'http: [::1]:, a space before the end'  "$P  http: \"@A, [::1]: \""
add 'http: ::1 without brackets'            "$P  http: \"@A, ::1:@B\""
add 'http: A,<nbsp>B'                       "$P  http: \"@A,\\\\u00a0@B\""
add 'http: " A" first, B'                   "$P  http: \" 127.0.0.1:@A,@B\""
add 'http: A, A twice'                      "$P  http: 127.0.0.1:@A, 127.0.0.1:@A"
add 'dns: A, 54 (privileged)'               "ports:\n  dns: @A, 54"
add 'dns: A,54 (privileged)'                "ports:\n  dns: @A,54"
add 'https: A, - (a lone sign)'             "$P  https: \"@A, -\""
add 'https: A,- (a lone sign)'              "$P  https: \"@A,-\""
add 'dns: A, + (a lone sign)'               "ports:\n  dns: \"@A, +\""
add 'dns: A,+ (a lone sign)'                "ports:\n  dns: \"@A,+\""
add 'http: A, and a space, unquoted'        "$P  http: @A, "
add 'http: ["A, B"], a comma in a list item' "$P  http: [\"@A, @B\"]"
for n in $(seq $i); do (cd "$W/$n"; exec "${bins[$n]}" serve -c "$W/$n/c.yml" >"$W/$n/log" 2>&1) & pids[$n]=$!; done
sleep 12
show() { b=$((20000+$1*10)); sed -E "s/\b$((b+1))\b/A/g;s/\b$((b+2))\b/B/g;s/\b$((b+3))\b/C/g;s/\b$((b+4))\b/D/g;s/\x1b\[[0-9;]*m//g"; }
SS=$(sudo ss -Hltnup)
for n in $(seq $i); do
  p=${pids[$n]}; c="$W/$n/c.yml"
  v=$(/tmp/blk validate -c "$c" 2>&1 | grep -q 'Configuration is valid' && echo valid || echo refused)
  if kill -0 "$p" 2>/dev/null; then
    l=$(grep "pid=$p," <<<"$SS" | awk '{print $1" "$5}' | show "$n" | sed -E 's/:[0-9]{4,5}$/:random/' | sort | paste -sd';')
    r="runs; $l"
    s=$(/tmp/blk blocking status -c "$c" 2>&1 | grep -q 'blocking enabled' && echo answers || echo 'no answer'); r="$r; blocking status: $s"
    case "${names[$n]}" in *clientGroups*) r="denied.test: $(dig +short +tries=1 +time=2 -p $((20000+n*10+4)) @127.0.0.1 denied.test 2>&1 | head -1)";; esac
  else
    wait "$p"; x=$?
    r="stops, exit $x, $(grep -c 'could not bind' "$W/$n/log") bind warnings: $(grep -v '^Usage\|^$\|^ ' "$W/$n/log" | tail -1 | show "$n" | sed -E 's/^\[[^]]*\] *//' | cut -c1-230)"
  fi
  case "${names[$n]}" in *privileged*) r="$r; warnings on a privileged port: $(grep -c 'privileged port(s)' "$W/$n/log"), $(grep -o 'privileged port(s).*' "$W/$n/log" | head -1 | show "$n" | cut -c1-120)";; esac
  printf '%s\t%s\n' "${names[$n]}" "validate: $v; $r"
done
kill "${pids[@]}" 2>/dev/null; wait 2>/dev/null; rm -rf "$W"; exit 0
)
