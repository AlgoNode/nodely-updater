# Run separately from the mixed benchmark so eight rows fill one permit page.
declare -A account
extra=()
for i in {1..9}; do
  who=$(member)
  prepare_native "$who"
  account[${node_key:2}]=$who
  if [[ $i == 9 ]]; then
    rootPage=$(box_hex "$(key_b64 '')")
    [[ ${#rootPage} == $(((32+233*8)*2)) ]]
    pivot=${rootPage:1928:64}
    next=$(unhex "81$pivot" | openssl base64 -A)
    extra=(--box "b64:$next" --empty-refs 2)
  fi
  set_level 193500 3 0 "$none" "$who"
done
left=$(box_hex "$(key_b64 '')")
right=$(box_hex "$next")
[[ ${left:0:64} == "$pivot" && ${right:64:64} == "$pivot" && ${right:0:64} == "$(printf '%064d' 0)" ]]
[[ $((${#left}+${#right})) == 4322 ]]
python3 - "$left" "$right" "${!account[@]}" <<'PY'
import sys
a,b=map(bytes.fromhex,sys.argv[1:3])
ids=[p[i:i+32].hex() for p in (a,b) for i in range(32,len(p),233)]
assert ids==sorted(sys.argv[3:]) and len(ids)==9
print("PASS median split, exact ID order and no lost rows")
PY
who=${account[$pivot]}
extra=()
deny 'page split' auto_book "${R[3]}" "$who"
note=$(unhex "$pivot$(printf '%0200d' 0)" | openssl base64 -A)
extra=(--noteb64 "$note" --box "b64:$next" --empty-refs 2)
measure_auto "auto non-root" "${R[3]}" "$who"
auto_book "${R[3]}" "$who"
right=$(box_hex "$next")
[[ ${right:352:2} == 03 ]]
echo "PASS stale route rejected, correct non-root row booked"
private_grant "$who" "$who" "$grants_hex" '' 1 >/dev/null
if goal app call --from "$delegate" --app-id "$delegation" --app-arg str:grant --app-arg "b64:$(unhex "$grants_hex" | openssl base64 -A)" --box "b64:$(page 71 32)" --empty-refs 1 --fee 10000 >"$lab/check" 2>&1; then
    echo "Revoked grant accepted" >&2
    exit 1
fi
python3 "$root/tests/avm-refusal.py" "$lab/check" 'record.length === 105' "$delegation=$root/contract/delegation/approval.teal"
echo 'PASS revoked grant refused'
