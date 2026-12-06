#!/usr/bin/env bash

# Exit immediately if a command exits with a non-zero status
set -e

# Colors for output
GREEN='\033[0;32m'
BLUE='\033[0;34m'
RED='\033[0;31m'
NC='\033[0m' # No Color

echo -e "${BLUE}=== Ultimate Automated Subdomain Reconnaissance & Permutation Script ===${NC}"

# 1. Ask user for input mode: Single domain or Domain List file
echo "Choose input method:"
echo "1) Single target domain"
echo "2) File containing a list of domains"
read -p "Select option [1 or 2]: " CHOICE

TARGETS=()

if [ "$CHOICE" == "1" ]; then
    read -p "Enter the target domain (e.g., target.com): " TARGET
    if [ -z "$TARGET" ]; then
        echo -e "${RED}Error: Target domain cannot be empty.${NC}"
        exit 1
    fi
    TARGETS+=("$TARGET")
elif [ "$CHOICE" == "2" ]; then
    read -p "Enter the path to the domain list file (e.g., domains.txt): " DOMAIN_FILE
    if [ ! -f "$DOMAIN_FILE" ]; then
        echo -e "${RED}Error: File '$DOMAIN_FILE' not found.${NC}"
        exit 1
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        line=$(echo "$line" | xargs)
        if [[ -n "$line" ]] && [[ ! "$line" =~ ^# ]]; then
            TARGETS+=("$line")
        fi
    done < "$DOMAIN_FILE"
else
    echo -e "${RED}Invalid selection. Exiting.${NC}"
    exit 1
fi

if [ ${#TARGETS[@]} -eq 0 ]; then
    echo -e "${RED}Error: No valid targets found to process.${NC}"
    exit 1
fi

# 2. Check for environment variables & wordlists
if [ -z "$DNS_WORDLIST" ]; then
    read -p "Enter path to DNS wordlist (required for bruteforce/fuzzing): " DNS_WORDLIST
fi

if [ -z "$DNS_WORDLIST" ] || [ ! -f "$DNS_WORDLIST" ]; then
    echo -e "${RED}Error: Valid DNS wordlist is required. Exiting.${NC}"
    exit 1
fi

if [ -z "$PERM_WORDLIST" ]; then
    read -p "Enter your Permutation Wordlist (leave blank to skip permutation): " PERM_WORDLIST
fi
 
if [ -z "$GITHUB_TOKEN" ]; then
    read -p "Enter your GitHub personal access token (leave blank to skip github-subdomains): " GITHUB_TOKEN
fi

# 3. Download public resolvers for puredns if not already present
RESOLVERS_FILE="resolvers.txt"
if [ ! -f "$RESOLVERS_FILE" ]; then
    echo -e "\n${BLUE}[+] Downloading fresh public resolvers for puredns...${NC}"
    sudo wget -q https://raw.githubusercontent.com/trickest/resolvers/main/resolvers.txt -O "$RESOLVERS_FILE"
else
    echo -e "\n${BLUE}[i] Using existing resolvers.txt file.${NC}"
fi

echo -e "\n${BLUE}[+] Starting full reconnaissance pipeline for ${#TARGETS[@]} target(s)...${NC}\n"

# 4. Loop through each target domain
for TARGET in "${TARGETS[@]}"; do
    echo -e "${BLUE}--------------------------------------------------${NC}"
    echo -e "${GREEN}[*] Processing Target: $TARGET${NC}"
    echo -e "${BLUE}--------------------------------------------------${NC}"

    # --- PHASE 1: Passive Recon & Initial Gathering ---
    echo -e "${GREEN}[1/11] Running crt.sh...${NC}"
    curl -s "https://crt.sh/?q=%25.$TARGET&output=json" \
      | jq -r '.[].name_value' 2>/dev/null \
      | sed 's/\*\.//g' \
      | tr ',' '\n' \
      | grep -oE "[A-Za-z0-9._-]+\.$TARGET" \
      | sort -u > "subs_crt_${TARGET}.txt" || true

    echo -e "${GREEN}[2/11] Running subfinder...${NC}"
    subfinder -d "$TARGET" -all  -o "subs_subfinder_${TARGET}.txt" || true

    echo -e "${GREEN}[3/11] Running assetfinder...${NC}"
    echo "$TARGET" | assetfinder -subs-only > "subs_assetfinder_${TARGET}.txt" || true

    echo -e "${GREEN}[4/11] Running amass (passive)...${NC}"
    amass enum -d "$TARGET" -o "subs_amass_${TARGET}.txt" || true

    echo -e "${GREEN}[5/11] Running findomain...${NC}"
    findomain -t "$TARGET" -u "subs_findomain_${TARGET}.txt" || true

    echo -e "${GREEN}[6/11] Running chaos...${NC}"
    chaos -d "$TARGET" -o "subs_chaos_${TARGET}.txt" || true

    if [ -n "$GITHUB_TOKEN" ]; then
        echo -e "${GREEN}[7/11] Running github-subdomains...${NC}"
        github-subdomains -d "$TARGET" -t "$GITHUB_TOKEN" -o "subs_github_${TARGET}.txt" || true
    fi

    # --- PHASE 2: Active Bruteforce & Resolution ---
    echo -e "${GREEN}[8/11] Running puredns bruteforce...${NC}"
    puredns bruteforce "$DNS_WORDLIST" "$TARGET" -r "$RESOLVERS_FILE" -w  "subs_puredns_${TARGET}.txt" || true

    echo -e "${GREEN}[9/11] Running dnsx...${NC}"
    dnsx -v -d "$TARGET" -w "$DNS_WORDLIST" -o "subs_dnsx_${TARGET}.txt" || true

    if [ -f "dnscan.py" ]; then
        echo -e "${GREEN}[10/11] Running dnscan.py...${NC}"
        python dnscan.py -d "$TARGET" -w "$DNS_WORDLIST" -t 300 | tee "subs_dnscan_${TARGET}.txt" || true
    fi

    # --- AGGREGATION STEP ---
    echo -e "\n${BLUE}[+] Aggregating all discovered subdomains for $TARGET...${NC}"
    cat *_${TARGET}.txt 2>/dev/null | grep -oE "[A-Za-z0-9._-]+\.$TARGET" | sort -u > "subs_all_${TARGET}.txt"
    TOTAL_SUBS=$(wc -l < "subs_all_${TARGET}.txt")
    echo -e "${GREEN}[✓] Total unique subdomains collected: $TOTAL_SUBS (Saved to subs_all_${TARGET}.txt)${NC}"

    # --- PERMUTATIONS & PREDICTION ---
    if [ -n "$PERM_WORDLIST" ] && [ -f "$PERM_WORDLIST" ] && [ "$TOTAL_SUBS" -gt 0 ]; then
        echo -e "\n${GREEN}[+] Generating permutations with gotator...${NC}"
        gotator -sub "subs_all_${TARGET}.txt" -perm "$PERM_WORDLIST" -depth 1 -numbers 3 -md | sort -u > "subs_permuted_${TARGET}.txt"
        
        echo -e "${GREEN}[+] Resolving permuted subdomains with puredns...${NC}"
        puredns resolve "subs_permuted_${TARGET}.txt" -r "$RESOLVERS_FILE" -w "subs_permuted_alive_${TARGET}.txt" || true
    else
        echo -e "${BLUE}[i] Skipping permutations (wordlist missing or no subdomains found).${NC}"
    fi

    # --- SUBDOMAIN FUZZING WITH FFUF ---
    echo -e "\n${GREEN}[+] Running ffuf fuzzing patterns...${NC}"
    ffuf -u "https://FUZZ.$TARGET" -w "$DNS_WORDLIST" -mc 200,301,302,403 -o "ffuf_standard_${TARGET}.json" -of json >/dev/null 2>&1 || true
    echo -e "\n${GREEN}[+] ffuf standard complete"
    ffuf -u "https://$TARGET-FUZZ" -w "$DNS_WORDLIST" -mc 200,301,302,403 -o "ffuf_hyphen_${TARGET}.json" -of json >/dev/null 2>&1 || true
    echo -e "\n${GREEN}[+] ffuf hyphen complete"
    ffuf -u "https://FUZZwww.$TARGET" -w "$DNS_WORDLIST" -mc 200,301,302,403 -o "ffuf_prefix_${TARGET}.json" -of json >/dev/null 2>&1 || true
    echo -e "\n${GREEN}[+] Running ffuf prefix completed"
    echo -e "${GREEN}[✓] Ffuf scans completed for $TARGET${NC}"

    echo -e "\n${GREEN}[+] Finished processing target: $TARGET${NC}\n"
done

echo -e "${BLUE}=== All Reconnaissance & Permutation Tasks Complete! ===${NC}"
