#!/bin/bash
# ===============================================================================
# FILE: validate.sh
# ===============================================================================
# Waits for pgweb to become reachable, then prints everything needed to
# connect: the pgweb URL, the settings for pgweb's sign-in form (endpoint,
# database, user, password, SSL mode) and the VM's SSH login.
#
# Passwords are read back from Key Vault, which stays the source of truth.
# The caller needs the "Key Vault Secrets Officer" role that apply grants;
# without it the lookup command is printed instead.
# ===============================================================================

# Enable strict shell behavior:
#   -e  Exit immediately on error
#   -u  Treat unset variables as errors
#   -o pipefail  Fail pipelines if any command fails
set -euo pipefail


# ===============================================================================
# CONFIGURATION
# ===============================================================================
RESOURCE_GROUP_NAME="postgres-rg"
PGWEB_PUBLIC_IP_NAME="pgweb-vm-public-ip"
PGWEB_PATH="/"
POSTGRES_NAME_PREFIX="postgres-instance"

MAX_ATTEMPTS=30
SLEEP_SECONDS=30


# ===============================================================================
# RESOLVE PGWEB PUBLIC DNS
# ===============================================================================
PGWEB_FQDN="$(az network public-ip show \
  --resource-group "${RESOURCE_GROUP_NAME}" \
  --name "${PGWEB_PUBLIC_IP_NAME}" \
  --query "dnsSettings.fqdn" \
  --output tsv)"

if [ -z "${PGWEB_FQDN}" ] || [ "${PGWEB_FQDN}" = "None" ]; then
  echo "ERROR: Could not resolve pgweb public FQDN."
  echo "ERROR: Ensure Public IP '${PGWEB_PUBLIC_IP_NAME}' exists."
  exit 1
fi

PGWEB_URL="http://${PGWEB_FQDN}${PGWEB_PATH}"


# ===============================================================================
# WAIT FOR PGWEB TO BECOME REACHABLE
# ===============================================================================
echo "NOTE: Waiting for pgweb to become available:"

attempt=1
until curl -sS "${PGWEB_URL}" >/dev/null 2>&1; do
  if [ "${attempt}" -ge "${MAX_ATTEMPTS}" ]; then
    echo "ERROR: pgweb did not become available after ${MAX_ATTEMPTS} attempts."
    echo "ERROR: Last checked URL: ${PGWEB_URL}"
    exit 1
  fi

  echo "NOTE: pgweb not reachable yet. Retry ${attempt}/${MAX_ATTEMPTS}."
  sleep "${SLEEP_SECONDS}"
  attempt=$((attempt + 1))
done


# ===============================================================================
# RESOLVE POSTGRES FLEXIBLE SERVER ENDPOINT
# ===============================================================================
POSTGRES_FQDN="$(az postgres flexible-server list \
  --resource-group "${RESOURCE_GROUP_NAME}" \
  --query "[?starts_with(name, '${POSTGRES_NAME_PREFIX}')].fullyQualifiedDomainName" \
  --output tsv)"

if [ -z "${POSTGRES_FQDN}" ] || [ "${POSTGRES_FQDN}" = "None" ]; then
  echo "ERROR: Could not resolve PostgreSQL Flexible Server endpoint."
  echo "ERROR: No server found with prefix '${POSTGRES_NAME_PREFIX}'."
  exit 1
fi


# ===============================================================================
# READ CREDENTIALS FROM KEY VAULT
# ===============================================================================
# Each secret is JSON {username, password}. The vault name carries a random
# suffix, so it is looked up in the resource group.
# ===============================================================================
VAULT_NAME="$(az keyvault list \
  --resource-group "${RESOURCE_GROUP_NAME}" \
  --query "[?starts_with(name, 'creds-kv-')].name | [0]" \
  --output tsv)"

# read_secret NAME: prints "<username> <password>", or nothing on failure.
read_secret() {
  az keyvault secret show --vault-name "${VAULT_NAME}" --name "$1" \
    --query value --output tsv 2>/dev/null \
    | jq -r '"\(.username) \(.password)"' 2>/dev/null || true
}

read -r PG_USER PG_PASSWORD <<<"$(read_secret postgres-credentials)" || true
read -r VM_USER VM_PASSWORD <<<"$(read_secret vm-credentials)" || true

lookup_hint() {
  echo "<unavailable> - run: az keyvault secret show" \
       "--vault-name ${VAULT_NAME} --name $1 --query value -o tsv"
}
PG_USER="${PG_USER:-postgres}"
PG_PASSWORD="${PG_PASSWORD:-$(lookup_hint postgres-credentials)}"
VM_USER="${VM_USER:-sysadmin}"
VM_PASSWORD="${VM_PASSWORD:-$(lookup_hint vm-credentials)}"


# ===============================================================================
# OUTPUT SUMMARY
# ===============================================================================
# The NOTE lines mirror pgweb's sign-in form, top to bottom.
# ===============================================================================
echo ""
echo "==============================================================================="
echo " azure-postgres - Validation Output"
echo "==============================================================================="
echo ""
printf "%-24s %s\n" "NOTE: pgweb URL:"   "${PGWEB_URL}"
echo ""
printf "%-24s %s\n" "NOTE: Host:"        "${POSTGRES_FQDN}"
printf "%-24s %s\n" "NOTE: Port:"        "5432"
printf "%-24s %s\n" "NOTE: Database:"    "pagila"
printf "%-24s %s\n" "NOTE: Username:"    "${PG_USER}"
printf "%-24s %s\n" "NOTE: Password:"    "${PG_PASSWORD}"
printf "%-24s %s\n" "NOTE: SSL mode:"    "require"
echo ""
printf "%-24s %s\n" "NOTE: VM SSH:"      "ssh ${VM_USER}@${PGWEB_FQDN}"
printf "%-24s %s\n" "NOTE: VM password:" "${VM_PASSWORD}"
echo ""
