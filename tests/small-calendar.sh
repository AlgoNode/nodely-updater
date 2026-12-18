# Sourced by bookings.sh with a funded gate and twenty distinct 0.1% validators.
small_nodes=()
for ((i=0;i<20;i++)); do small_nodes+=("$(addr "Small$i")"); done
# Start early in a fresh hour so the test cannot cross a real clock boundary.
base=$((($(timestamp)/3600+2)*3600))
advance_to "$((base+10))"
first=$((base+3600))
# Only the beginning of the last UTC hour falls inside the rolling horizon.
last=$((base+24*3600))
book "${small_nodes[19]}" "$last"
read -r last_start _ <<< "$(permit "${small_nodes[19]}")"
((last_start==last))
deny 'requested hour full' book "${small_nodes[18]}" "$last"
cancel "${small_nodes[19]}"
for ((i=0;i<15;i++)); do
    book "${small_nodes[i]}" 0
    read -r start end weight <<< "$(permit "${small_nodes[i]}")"
    ((start/3600==first/3600 && (start-first)%240==0 && end>start && end<=first+3600 && weight==1010000))
    echo "$start" >> "$lab/small-starts"
done
[[ $(sort -nu "$lab/small-starts" | wc -l) -eq 15 ]]
deny 'requested hour full' book "${small_nodes[15]}" "$first"
book "${small_nodes[15]}" 0
read -r spill _ <<< "$(permit "${small_nodes[15]}")"
((spill==first+3600))
# Cancellation and replacement return exactly one unused position.
read -r released _ <<< "$(permit "${small_nodes[3]}")"
cancel "${small_nodes[3]}"
book "${small_nodes[15]}" 0
read -r reused _ <<< "$(permit "${small_nodes[15]}")"
((reused==released))
advance_to "$((first+5))"
book "${small_nodes[3]}" 1
priority_row=$(calendar_value)
deny 'member already charged this hour' book "${small_nodes[3]}" 1
cancel "${small_nodes[3]}"
deny 'member already charged this hour' book "${small_nodes[3]}" 1
book "${small_nodes[3]}" 0
deny 'member already charged this hour' book "${small_nodes[3]}" 1
cancel "${small_nodes[3]}"
[[ $(calendar_value) == "$priority_row" ]]
for i in 16 17 18 19; do
    book "${small_nodes[i]}" 1
    read -r start end weight <<< "$(permit "${small_nodes[i]}")"
    ((start>=first && start<first+3600 && end>start && end<=first+3600))
done
deny 'requested hour full' book "${small_nodes[19]}" 1
cancel "${small_nodes[19]}"
deny 'requested hour full' book "${small_nodes[19]}" 1
deny 'priority requires a small validator' book "$one" 1
deny 'hour outside calendar' book "${small_nodes[19]}" "$((first+25*3600))"
echo 'PASS 15 distinct evenly spaced starts, overflow, future cancellation and a shared 20-start cap including current-hour priority'

# One vote sets the whole policy; the growth reserve (500) and hold length (30,900) keep their defaults.
policy_abi='setPolicy(uint64,uint64,uint64,uint64,uint64,uint64)void'
policy_vote() { call "$1" "$policy_abi" --arg "$2" --arg "$3" --arg "$4" --arg "$5" --arg 500 --arg 30900; }
seq=$(sequence)
deny 'not a current admin' policy_vote "$delegate" "$seq" 2 3 20000
deny 'invalid hourly limits' policy_vote "$tiny" "$seq" 3 2 20000
deny 'invalid small stake threshold' policy_vote "$tiny" "$seq" 2 3 0
policy_vote "$tiny" "$seq" 2 3 20000
policy_vote "$two" "$seq" 2 4 20000
[[ $(sequence) == "$seq" ]]
deny 'priority requires a small validator' book "$one" 1
policy_vote "$medium" "$seq" 2 3 20000
[[ $(sequence) == "$((seq+1))" ]]
deny 'stale governance sequence' policy_vote "$two" "$seq" 2 4 20000
# An already full hour stays full after a reduction. The 1% account now qualifies as small.
deny 'requested hour full' book "$one" 1
advance_to "$((first+3600+10))"
book "${small_nodes[3]}" 1
echo 'PASS one priority charge survives cancellation and replacement, and the next hour is available'
advance_to "$((first+25*3600+10))"
book "$one" 1
read -r start end weight <<< "$(permit "$one")"
((weight==1020000 && end>start))
book "${small_nodes[0]}" 0
book "${small_nodes[1]}" 0
read -r first_start _ <<< "$(permit "${small_nodes[0]}")"
read -r second_start _ <<< "$(permit "${small_nodes[1]}")"
((second_start-first_start==1800))
book "${small_nodes[2]}" 0
read -r spill _ <<< "$(permit "${small_nodes[2]}")"
((spill==first_start+3600))
echo 'PASS exact-payload majority votes change both hourly limits and the strict stake threshold; the 25-row ring safely expires old counts'
