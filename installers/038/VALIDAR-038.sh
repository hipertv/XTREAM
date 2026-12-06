#!/usr/bin/env bash
# =============================================================================
# VALIDAR-038.sh — Validação pós-atualização 0.3.8 do Gestor XUI
# Projeto: github.com/hipertv/tuti (NÃO recriar o projeto)
# Site: https://gestor.hiperapps.online
# Uso:  sudo bash VALIDAR-038.sh
#
# Confere:
#   - Versão ativa 0.3.8
#   - Serviços systemd ativos (domain-v1 e domain-v1-control)
#   - Sockets systemd ativos (gateway e renewal)
#   - Integridade do banco ativo (PRAGMA integrity_check) — bancos históricos NÃO tocados
#   - Presença das duas migrações novas em pb_migrations
#   - Chave pública ativa (hash esperado da nova chave)
#   - Site https://gestor.hiperapps.online respondendo
#
# NÃO altera nada: somente leitura e validações.
# =============================================================================
set -euo pipefail

BASE="/opt/gestor-saas-multiagente"
ACTIVE="$BASE/domain-v1"
CONTROL="$ACTIVE/saas-control"
RELEASE="$BASE/release-038-TBD8N5ur"

SERVICES=(gestor-saas-domain-v1.service gestor-saas-domain-v1-control.service)
SOCKETS=(gestor-xui-gateway.socket gestor-xui-renewal.socket)
MIGRATIONS=(1796220012_xui_sync_runs_progress.js 1796220013_xui_sync_import_mappings.js)
PUB_SHA256_ESPERADO="a76b57207742ec9b431fe9ac6c990372d80ae7938f38ea6abf2b1762b36e03b2"
SITE="https://gestor.hiperapps.online"

mkdir -p "$RELEASE"
LOG_FILE="$RELEASE/VALIDAR-038-$(date +%Y%m%d-%H%M%S).log"
log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG_FILE" >&2; }
fail=0
check() { # check "<descrição>" <comando...>
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then
    log "OK: $desc"
  else
    log "FALHA: $desc"
    fail=$((fail+1))
  fi
}

[[ $EUID -ne 0 ]] && { log "ERRO: executar como root."; exit 1; }

log "=== VALIDAÇÃO 0.3.8 do Gestor XUI ==="

# --- Versão ativa 0.3.8 ------------------------------------------------------
CURRENT_VERSION=""
for f in "$CONTROL/VERSION" "$ACTIVE/VERSION" "$CONTROL/version" "$ACTIVE/version"; do
  if [[ -f "$f" ]]; then
    CURRENT_VERSION=$(tr -d '[:space:]' < "$f" | cut -c1-16 || true)
    log "Arquivo de versão: $f = $CURRENT_VERSION"
    break
  fi
done
if [[ "$CURRENT_VERSION" == "0.3.8" ]]; then
  log "OK: versão ativa 0.3.8."
else
  log "FALHA: versão ativa é '${CURRENT_VERSION:-desconhecida}' (esperado 0.3.8)."
  fail=$((fail+1))
fi
# Fonte oficial da versão instalada: catálogo do atualizador (control.upgrade
# mantém control/catalog.sqlite, tabela state(id=1, version)). Se divergir do
# VERSION, o estado real não é o declarado.
if command -v sqlite3 >/dev/null 2>&1; then
  for cat in "$CONTROL/catalog.sqlite" "$ACTIVE/catalog.sqlite"; do
    if [[ -f "$cat" ]]; then
      CAT_VERSION=$(sqlite3 "file:$cat?mode=ro" "SELECT version FROM state WHERE id=1" 2>/dev/null || true)
      if [[ "$CAT_VERSION" == "0.3.8" ]]; then
        log "OK: catálogo do atualizador ($cat) confirma 0.3.8."
      else
        log "FALHA: catálogo do atualizador ($cat) registra '${CAT_VERSION:-vazio}' (esperado 0.3.8)."
        fail=$((fail+1))
      fi
      break
    fi
  done
else
  log "AVISO: sqlite3 indisponível — catálogo do atualizador não conferido."
fi

# --- Serviços systemd ---------------------------------------------------------
for svc in "${SERVICES[@]}"; do
  check "serviço $svc ativo" systemctl is-active --quiet "$svc"
done
# --- Sockets systemd ----------------------------------------------------------
for sock in "${SOCKETS[@]}"; do
  check "socket $sock ativo" systemctl is-active --quiet "$sock"
done

# --- Integridade do banco ativo (somente leitura) ------------------------------
ACTIVE_DB=$(find "$ACTIVE" -maxdepth 5 -path '*pb_data*' -name 'data.db' 2>/dev/null | head -n1 || true)
if [[ -z "$ACTIVE_DB" ]]; then
  ACTIVE_DB=$(find "$ACTIVE" -maxdepth 5 -path '*pb_data*' -name '*.db' 2>/dev/null | head -n1 || true)
fi
if [[ -n "$ACTIVE_DB" ]] && command -v sqlite3 >/dev/null 2>&1; then
  log "Banco ativo: $ACTIVE_DB"
  INTEGRITY=$(sqlite3 "file:$ACTIVE_DB?mode=ro" "PRAGMA integrity_check" 2>/dev/null || echo "erro")
  if [[ "$INTEGRITY" == "ok" ]]; then
    log "OK: integridade do banco ativo (integrity_check = ok)."
  else
    log "FALHA: integridade do banco ativo: $INTEGRITY"
    fail=$((fail+1))
  fi
  # Confere se as tabelas das migrações novas existem no banco ativo
  for t in xui_sync_runs_progress xui_sync_import_mappings; do
    TABLE_OK=$(sqlite3 "file:$ACTIVE_DB?mode=ro" \
      "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='$t'" 2>/dev/null || echo 0)
    if [[ "$TABLE_OK" -ge 1 ]]; then
      log "OK: tabela '$t' presente no banco ativo."
    else
      log "FALHA: tabela '$t' AUSENTE no banco ativo (migração não aplicada?)."
      fail=$((fail+1))
    fi
  done
else
  log "AVISO: banco ativo não localizado ou sqlite3 indisponível — integridade não verificada."
fi

# --- Migrações novas presentes em pb_migrations --------------------------------
PB_MIG_DIR=""
for cand in "$CONTROL/pb_migrations" "$ACTIVE/pb_migrations" "$CONTROL/pb/pb_migrations" "$ACTIVE/pb/pb_migrations" "$CONTROL/pocketbase/pb_migrations" "$ACTIVE/pocketbase/pb_migrations"; do
  [[ -d "$cand" ]] && { PB_MIG_DIR="$cand"; break; }
done
if [[ -n "$PB_MIG_DIR" ]]; then
  for mig in "${MIGRATIONS[@]}"; do
    check "migração $mig presente em $PB_MIG_DIR" test -f "$PB_MIG_DIR/$mig"
  done
else
  log "AVISO: diretório pb_migrations não localizado nos caminhos padrão — conferir manualmente."
fi

# --- Chave pública ativa --------------------------------------------------------
PUB_ATIVA=""
for cand in "$CONTROL/operator.pem" "$ACTIVE/operator.pem" "$CONTROL/keys/operator.pem" "$ACTIVE/keys/operator.pem"; do
  [[ -f "$cand" ]] && { PUB_ATIVA="$cand"; break; }
done
if [[ -n "$PUB_ATIVA" ]]; then
  PUB_SHA=$(sha256sum "$PUB_ATIVA" | awk '{print $1}')
  if [[ "$PUB_SHA" == "$PUB_SHA256_ESPERADO" ]]; then
    log "OK: chave pública ativa confere com a nova chave ($PUB_ATIVA)."
  else
    log "FALHA: hash da chave pública ativa diverge do esperado ($PUB_ATIVA)."
    fail=$((fail+1))
  fi
else
  log "AVISO: chave pública ativa não localizada nos caminhos padrão."
fi

# --- Site público ----------------------------------------------------------------
SITE_CODE=$(curl -s -o /dev/null -w '%{http_code}' "$SITE" --max-time 15 || true)
if [[ "$SITE_CODE" == "200" ]]; then
  log "OK: $SITE respondeu HTTP 200."
else
  log "FALHA: $SITE respondeu HTTP ${SITE_CODE:-sem resposta} (esperado 200)."
  fail=$((fail+1))
fi

# --- Resultado --------------------------------------------------------------------
if [[ "$fail" -eq 0 ]]; then
  log "=== VALIDAÇÃO CONCLUÍDA: TUDO OK (0 falhas) ==="
  exit 0
else
  log "=== VALIDAÇÃO CONCLUÍDA COM $fail FALHA(S) — revisar o log acima ==="
  exit 1
fi
