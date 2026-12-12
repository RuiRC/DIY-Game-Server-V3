#!/usr/bin/env bash
# open-port.sh - open TCP or UDP ports on an Oracle Ubuntu VM.
# Adds the rule above Oracle's REJECT rule, both live and in /etc/iptables/rules.v4.
# Usage, as root (sudo -i first): ./open-port.sh
set -euo pipefail

RULES=/etc/iptables/rules.v4

[[ $EUID -eq 0 ]] || { echo "Run it as root: sudo -i, then ./open-port.sh"; exit 1; }
[[ -f $RULES ]] || { echo "$RULES not found."; exit 1; }

# 1. Protocol
read -rp "Protocol (tcp/udp): " proto
proto=${proto,,}
[[ $proto == tcp || $proto == udp ]] || { echo "Protocol must be tcp or udp."; exit 1; }

# 2. One port or several
read -rp "One port or multiple? (1/m): " mode
mode=${mode,,}
case $mode in
  1|one)        read -rp "Port: " ports ;;
  m|multiple)   read -rp "Ports, comma-separated (e.g. 2022,25565): " ports ;;
  *)            echo "Answer 1 or m."; exit 1 ;;
esac
ports=${ports// /}

# 3. Check the ports
IFS=',' read -ra list <<< "$ports"
(( ${#list[@]} >= 1 )) || { echo "No port given."; exit 1; }
for p in "${list[@]}"; do
  if ! [[ $p =~ ^[0-9]+$ ]] || (( p < 1 || p > 65535 )); then
    echo "Invalid port: '$p'"; exit 1
  fi
done
if [[ $mode == 1 || $mode == one ]] && (( ${#list[@]} != 1 )); then
  echo "You chose one port but entered ${#list[@]}."; exit 1
fi
(( ${#list[@]} <= 15 )) || { echo "At most 15 ports per rule."; exit 1; }

if (( ${#list[@]} == 1 )); then
  match=(-p "$proto" --dport "$ports")
else
  match=(-p "$proto" -m multiport --dports "$ports")
fi
rule="-A INPUT ${match[*]} -j ACCEPT"

# 4. Find Oracle's REJECT rule
line=$(iptables -L INPUT -n --line-numbers | awk '$2 == "REJECT" {print $1; exit}')
[[ -n $line ]] || { echo "No REJECT rule in INPUT. Nothing changed."; exit 1; }

echo
echo "About to add: $rule"
read -rp "Continue? (y/n): " ok
[[ ${ok,,} == y ]] || { echo "Cancelled."; exit 0; }

# 5. Live rule (active now)
if iptables -C INPUT "${match[@]}" -j ACCEPT 2>/dev/null; then
  echo "Live rule already present, skipped."
else
  iptables -I INPUT "$line" "${match[@]}" -j ACCEPT
  echo "Live rule added at line $line."
fi

# 6. Saved rule (survives reboot). Edits the file only; never reloads it, so Docker's rules stay.
if grep -qxF -- "$rule" "$RULES"; then
  echo "Already in $RULES, skipped."
elif grep -q '^-A INPUT -j REJECT' "$RULES"; then
  cp "$RULES" "$RULES.bak"
  sed -i "/^-A INPUT -j REJECT/i $rule" "$RULES"
  echo "Added to $RULES (backup: $RULES.bak)."
else
  echo "No REJECT line in $RULES. Add this line by hand: $rule"
fi

echo
iptables -L INPUT -n --line-numbers
