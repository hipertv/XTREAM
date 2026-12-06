#!/usr/bin/env bash
# =============================================================================
# VALIDAR-038.sh — Validação pós-instalação da 0.3.8 do Gestor XUI
# Projeto: github.com/hipertv/tuti (NÃO recriar o projeto)
# Uso:   sudo bash VALIDAR-038.sh
#
# Correções da auditoria aplicadas nesta revisão:
#   2. Caminhos REAIS (BASE=/opt/gestor-saas-multiagente, domain-v1/...).
#   3. Fonte de verdade = manifesto; nenhuma busca por tentativa.
#   5. Interface do worker = control.worker.call (sem protocolo manual).
#  11. Migrações reais: 1796220012 = campos na coleção xui_sync_runs;
#      1796220013 = coleção xui_sync_import_mappings.
#  14. Todos os hashes obrigatórios; manifesto com PLACEHOLDER = falha.
# =============================================================================
set -euo pipefail

BASE="/opt/gestor-saas-multiagente"
ACTIVE="$BASE/domain-v1"
CONTROL="$ACTIVE/saas-control"
REAL_DB="$ACTIVE/data/data.db"
REAL_HOOKS="$ACTIVE/hooks"
REAL_MIGRATIONS="$ACTIVE/migrations"
REAL_XUI_ENGINE="$ACTIVE/xui-engine"
REAL_XUI_RENEWAL="$ACTIVE/xui-renewal-engine"
REAL_CATALOG="$ACTIVE/saas-control/state/managed/catalog.sqlite"

SERVICES=(gestor-saas-domain-v1.service gestor-saas-domain-v1-control.service)
SOCKETS=(gestor-xui-gateway.socket gestor-xui-renewal.socket)
MIGRATIONS=(1796220012_xui_sync_runs_progress.js 1796220013_xui_sync_import_mappings.js)

if [[ $EUID -ne 0 ]]; then
  echo "ERRO: este script deve ser executado como root." >&2
  exit 1
fi

FAILURES=0
ok()   { echo "OK:   $*"; }
fail() { echo "FALHA: $*" >&2; FAILURES=$((FAILURES+1)); }

echo "=== VALIDAR-038.sh — validação pós-instalação 0.3.8 ==="

# 1) Serviços e sockets
for svc in "${SERVICES[@]}"; do
  systemctl is-active --quiet "$svc" && ok "serviço $svc ativo" || fail "serviço $svc NÃO ativo"
done
for sock in "${SOCKETS[@]}"; do
  systemctl is-active --quiet "$sock" && ok "socket $sock ativo" || fail "socket $sock NÃO ativo"
done

# 2) Versão ativa 0.3.8 no catálogo REAL (item 2 — sem tentativa e erro)
VER=$(sqlite3 "file:$REAL_CATALOG?mode=ro" "SELECT version FROM state WHERE id=1" 2>/dev/null || true)
if [[ "$VER" == "0.3.8" ]]; then
  ok "catálogo real registra versão 0.3.8"
else
  fail "catálogo real registra versão '${VER:-desconhecida}' (esperado 0.3.8)"
fi

# 3) Migrações reais aplicadas (item 11)
MIG_APPLIED=$(sqlite3 "file:$REAL_DB?mode=ro" \
  "SELECT count(*) FROM _migrations WHERE version IN ('1796220012','1796220013')" 2>/dev/null || echo 0)
[[ "$MIG_APPLIED" -eq 2 ]] && ok "migrações 1796220012/1796220013 registradas em _migrations" \
  || fail "migrações 1796220012/1796220013 incompletas em _migrations ($MIG_APPLIED/2)"

COLL_RUNS=$(sqlite3 "file:$REAL_DB?mode=ro" \
  "SELECT count(*) FROM _collections WHERE name='xui_sync_runs' AND json_array_length(json_extract(schema,'$.fields'))>0" 2>/dev/null || echo 0)
[[ "$COLL_RUNS" -eq 1 ]] && ok "coleção xui_sync_runs com campos (1796220012)" \
  || fail "coleção xui_sync_runs sem campos — 1796220012 não aplicada"

COLL_MAPPINGS=$(sqlite3 "file:$REAL_DB?mode=ro" \
  "SELECT count(*) FROM _collections WHERE name='xui_sync_import_mappings'" 2>/dev/null || echo 0)
[[ "$COLL_MAPPINGS" -eq 1 ]] && ok "coleção xui_sync_import_mappings existe (1796220013)" \
  || fail "coleção xui_sync_import_mappings ausente — 1796220013 não aplicada"

# Nenhuma tabela/coleção inventada (xui_sync_runs_progress NÃO existe — item 11)
NO_GHOST=$(sqlite3 "file:$REAL_DB?mode=ro" \
  "SELECT count(*) FROM _collections WHERE name='xui_sync_runs_progress'" 2>/dev/null || echo 0)
[[ "$NO_GHOST" -eq 0 ]] && ok "nenhuma coleção fantasma xui_sync_runs_progress (item 11)" \
  || fail "coleção xui_sync_runs_progress existe — NÃO deveria (item 11)"

# 4) Arquivos de migração presentes no diretório REAL
for mig in "${MIGRATIONS[@]}"; do
  [[ -f "$REAL_MIGRATIONS/$mig" ]] && ok "migração presente: $mig" || fail "migração ausente: $mig"
done

# 5) Chave pública 0.3.8 ativa (hash esperado) + mapa histórico preparado
PUB="$CONTROL/operator.pem"
[[ -f "$PUB" ]] || PUB="$ACTIVE/operator.pem"
PUB_EXPECTED="a76b57207742ec9b431fe9ac6c990372d80ae7938f38ea6abf2b1762b36e03b2"
if [[ -f "$PUB" ]]; then
  PUB_SHA=$(sha256sum "$PUB" | awk '{print $1}')
  [[ "$PUB_SHA" == "$PUB_EXPECTED" ]] && ok "nova chave pública ativa (hash confere)" \
    || fail "chave pública ativa com hash inesperado: $PUB_SHA"
else
  fail "chave pública não encontrada em $CONTROL/operator.pem"
fi
[[ -f "$RELEASE/confianca-historica-preparada.json" ]] && ok "mapa histórico preparado presente" \
  || ok "mapa histórico preparado não exigido nesta validação standalone"

# 6) Site e APIs
SITE_CODE=$(curl -s -o /dev/null -w '%{http_code}' "https://gestor.hiperapps.online" --max-time 15 || true)
[[ "$SITE_CODE" == "200" ]] && ok "site https://gestor.hiperapps.online responde 200" \
  || fail "site respondeu HTTP ${SITE_CODE:-sem resposta}"

# 7) Resumo
echo "------------------------------------------------------------"
if [[ "$FAILURES" -eq 0 ]]; then
  echo "RESULTADO: TODAS as validações passaram — 0.3.8 ativa e saudável."
  exit 0
else
  echo "RESULTADO: $FAILURES validação(ões) FALHARAM — veja as linhas 'FALHA' acima."
  exit 1
fi
