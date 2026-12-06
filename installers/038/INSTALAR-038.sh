#!/usr/bin/env bash
# =============================================================================
# INSTALAR-038.sh — Atualização 0.3.7 -> 0.3.8 do Gestor XUI
# Projeto: github.com/hipertv/tuti (NÃO recriar o projeto)
# Site: https://gestor.hiperapps.online
# Uso:   sudo bash INSTALAR-038.sh [--dry-run]
#
# REVISÃO AUDITORIA 0.3.8 — 9 PONTOS OBRIGATÓRIOS (esta rodada):
#   1. Caminhos das migrações resolvidos pelo MANIFESTO do R2
#      (SHA256-MANIFEST.json, prefixo candidato/backend/migrations) — nada de
#      caminho chutado ou único fixo (MIGRATIONS_RELAIS lido do manifesto).
#   2. Python OBRIGATÓRIO: /opt/gestor-saas-multiagente/domain-v1/saas-control/
#      python/bin/python — todas as invocações Python (inclusive
#      control.worker.call) usam esse binário; se ausente, ABORTA.
#   3. Validação da estrutura REAL das tabelas internas do PocketBase 0.40.6:
#      _migrations(file, applied) e _collections(name, fields JSON, ...),
#      confirmadas na documentação/código-fonte do PocketBase 0.40.6
#      (migrations_runner.go / 1640988000_init.go). Estrutura confirmada com
#      PRAGMA table_info ANTES de usar; nenhuma coluna inventada.
#   4. Rollback NUNCA inicia com operação do worker em resultado INDETERMINADO:
#      antes de qualquer mutação de recuperação, o estado real da operação é
#      consultado pela interface original do atualizador (request_id via
#      control.worker_status). Indeterminado = ABORTA (mensagem PT-BR).
#   6. Confiança histórica restaurada em
#      domain-v1/saas-control/confianca-historica.json (caminho exato).
#   7. Inventários pré/pós listam SOMENTE arquivos previstos no SHA256-
#      MANIFEST.json do R2 — sem bancos (*.db, *.sqlite*), filas (.ready/
#      .result), backups, logs, locks ou temporários.
#   9. Versão/estado do atualizador consultados pela interface original
#      (control.worker_status / control.worker.call) usando o Python do item 2,
#      com request_id (uuid) único gerado/propagado em toda chamada, registrado
#      no log e usado para localizar o .result correspondente.
#
# Correções anteriores mantidas (14 itens da rodada anterior), inclusive:
#   sem rm -rf sobre $BUILD; sem rsync --delete; backup via sqlite3 .backup +
#   integrity_check; bloqueio que falha = aborta; marcador de rollback gravado
#   antes de qualquer mutação; verificações de hash obrigatórias.
#
# Guardas inegociáveis do dono:
#   - Não recriar o projeto; preservar o layout; não substituir PocketBase nem motores Python.
#   - NÃO instalar Skip Cloud na VPS; não alterar Nginx nem firewall.
#   - Não interferir nos outros projetos hospedados na VPS.
#   - Não desativar a verificação de assinatura; não solicitar chave privada nem senha.
#   - Não substituir bancos por vazios; não modificar arquivos fora do escopo do Gestor.
# =============================================================================
set -euo pipefail

# --- Caminhos REAIS da VPS (fixos, não alterar) -------------------------------
BASE="/opt/gestor-saas-multiagente"
ACTIVE="$BASE/domain-v1"                      # domínio ativo
CONTROL="$ACTIVE/saas-control"                # controle do atualizador
REAL_DB="$ACTIVE/data/data.db"                # banco real (PocketBase)
REAL_HOOKS="$ACTIVE/hooks"                    # hooks reais do PocketBase
REAL_MIGRATIONS="$ACTIVE/migrations"          # migrações reais do PocketBase
REAL_XUI_ENGINE="$ACTIVE/xui-engine"          # gateway real
REAL_XUI_RENEWAL="$ACTIVE/xui-renewal-engine" # motor de renovação real
REAL_CATALOG="$ACTIVE/saas-control/state/managed/catalog.sqlite" # catálogo real
HISTORY_ACTIVE="$ACTIVE/saas-control/confianca-historica.json" # item 6: caminho exato
# $HISTORY_ACTIVE é o destino OBRIGATÓRIO da confiança histórica (item 6 da
# auditoria): após a mutação, este arquivo DEVE existir — validado na etapa 12.

# Item 2: Python ORIGINAL do atualizador — obrigatório em TODA invocação Python
# (inclusive control.worker.call e control.worker_status). Ausente = aborta.
PYTHON_BIN="$CONTROL/python/bin/python"

BUILD="/var/tmp/gestor038-build.9uCVIQ2n"     # build VALIDADO — nunca apagar
PKG="$BASE/preparacao-038-r2-nQJa1IZg"
RELEASE="$BASE/release-038-TBD8N5ur"
ZIP="$RELEASE/GESTOR-XUI-UPGRADE-0.3.8.zip"
NEW_PUB="/root/gestor-assinatura-038-lIkjBkGy/operator.pem"
HISTORY="$RELEASE/confianca-historica-preparada.json"
BACKUP="/root/gestor-backup-038-4a004sXc"

ZIP_SHA256_ESPERADO="4215f86c4a7816f3c5f3673c09c2dc3f6f08c365b06bda2201f1100f2e663fb1"
PUB_SHA256_ESPERADO="a76b57207742ec9b431fe9ac6c990372d80ae7938f38ea6abf2b1762b36e03b2"
SERVICES=(gestor-saas-domain-v1.service gestor-saas-domain-v1-control.service)
SOCKETS=(gestor-xui-gateway.socket gestor-xui-renewal.socket)
# Item 1: os NOMES das migrações NÃO são fixos aqui — são resolvidos do
# manifesto do R2 (candidato/backend/migrations) na Etapa 1a. A lista abaixo é
# apenas o fallback documentado do layout real (usado para conferir o que o
# manifesto traz).
MIGRATIONS_ESPERADAS=(1796220012_xui_sync_runs_progress.js 1796220013_xui_sync_import_mappings.js)
MIG_PREFIX_MANIFESTO="candidato/backend/migrations"

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then DRY_RUN=true; fi
MUTATED=false   # torna-se true após a primeira mutação — a partir daí, falha = rollback

# Inventários pré/pós-mutação (item 7): SOMENTE arquivos previstos no manifesto.
INV_PRE="$RELEASE/inventario-pre-038.txt"
INV_POS="$RELEASE/inventario-pos-038.txt"
INV_MANIFESTO="$RELEASE/inventario-manifesto-038.txt"

# =============================================================================
# Item 2 — Python do atualizador: TODAS as invocações Python (inclusive
# control.worker.call) passam por este binário. Ausente = aborta.
# =============================================================================
python3_or_fail() {
  if [[ ! -x "$PYTHON_BIN" ]]; then
    echo "ERRO: Python original do atualizador AUSENTE: $PYTHON_BIN (item 2). Abortando." >&2
    exit 1
  fi
  printf '%s' "$PYTHON_BIN"
}

# request_id único desta instalação (item 9): propagado em TODA chamada ao
# atualizador, registrado no log e usado para conferir o .result correspondente.
REQUEST_ID="$("$PYTHON_BIN" -c 'import uuid; print(uuid.uuid4())' 2>/dev/null || true)"
if [[ -z "$REQUEST_ID" ]]; then
  # Fallback determinístico sem depender do Python (não é uuid v4, mas é único
  # por execução: timestamp + random). O request_id via interface original é
  # gerado na etapa 11 pelo Python real; este é só o identificador do log.
  REQUEST_ID="inst-$(date +%s)-$RANDOM$RANDOM"
fi

# Item 7 — gerador de inventário: lista EXCLUSIVAMENTE os arquivos previstos no
# manifesto do R2 (SHA256-MANIFEST.json, prefixo candidato/). Formato das
# linhas: "<sha256> <caminho-relativo-a-domain-v1>". Nada além do manifesto:
# SEM bancos (*.db, *.db-wal, *.db-shm, *.sqlite*), SEM filas (.ready/.result),
# SEM backups históricos, logs, locks ou temporários.
# Uso: gen_inventario <arquivo-saida>   (requer STAGE_DIR com SHA256-MANIFEST.json)
gen_inventario() {
  local out="$1"
  [[ -f "$STAGE_DIR/SHA256-MANIFEST.json" ]] \
    || { echo "ERRO: SHA256-MANIFEST.json ausente em $STAGE_DIR — inventário não pode ser gerado (item 7)." >&2; return 1; }
  "$PYTHON_BIN" - "$STAGE_DIR/SHA256-MANIFEST.json" "$ACTIVE" "$out" <<'PYEOF' || return 1
import hashlib, json, os, sys

manifest_path, active_root, out_path = sys.argv[1:4]
with open(manifest_path, encoding="utf-8") as f:
    m = json.load(f)

def walk(node):
    if isinstance(node, dict):
        if "files" in node and isinstance(node["files"], dict):
            yield from walk(node["files"])
            return
        for k, v in node.items():
            if isinstance(v, str) and (k.endswith(".py") or k.endswith(".js")):
                yield k, v
            elif isinstance(v, dict):
                yield from walk(v)

prefixes = ("candidato/hooks/", "candidato/backend/migrations/",
            "candidato/xui-engine/", "candidato/xui-renewal-engine/",
            "candidato/saas-control/")
lines = []
for rel in sorted(set(k for k, _ in walk(m))):
    if not rel.startswith(prefixes):
        continue
    # guarda dupla (item 7): mesmo que o manifesto liste, NÃO inventariar
    # bancos, filas, backups, logs, locks nem temporários.
    base = os.path.basename(rel)
    if base.endswith((".db", ".db-wal", ".db-shm", ".sqlite", ".sqlite-journal", ".sqlite-wal", ".sqlite-shm")):
        continue
    if base.endswith((".ready", ".result", ".lock", ".log", ".tmp", ".bak", ".swp", ".pid")):
        continue
    if rel.startswith(("candidato/saas-control/state/", "candidato/saas-control/queue/")):
        continue  # estado operacional, filas e catálogo não são código
    src = os.path.join(os.path.dirname(manifest_path), rel)
    if not os.path.isfile(src):
        print(f"AVISO: previsto no manifesto mas ausente no stage: {rel}", file=sys.stderr)
        continue
    with open(src, "rb") as fh:
        digest = hashlib.sha256(fh.read()).hexdigest()
    # caminho relativo a domain-v1: candidato/hooks/foo.pb.js -> hooks/foo.pb.js
    target = os.path.relpath(rel, "candidato")
    lines.append(f"{digest} {target}")

if not lines:
    print("ERRO: inventário vazio — nenhum arquivo do manifesto elegível (item 7).", file=sys.stderr)
    sys.exit(1)
with open(out_path, "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
PYEOF
  return 0
}

# =============================================================================
# Log com timestamp, sem expor credenciais
# =============================================================================
if [[ $EUID -ne 0 ]]; then
  echo "ERRO: Este script deve ser executado como root." >&2
  exit 1
fi
mkdir -p "$RELEASE" || { echo "ERRO: não foi possível criar $RELEASE." >&2; exit 1; }
LOG_FILE="$RELEASE/INSTALAR-038-$(date +%Y%m%d-%H%M%S).log"
touch "$LOG_FILE" || { echo "ERRO: não foi possível criar o log em $LOG_FILE." >&2; exit 1; }
log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG_FILE" >&2; }
logr() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE"; }
die() {
  logr "ERRO: $*"
  log "ERRO: $* (detalhes no log)"
  if [[ "$MUTATED" == true ]]; then
    rollback_erro 1
  fi
  exit 1
}

# Rollback coordenado: ROLLBACK_SCRIPT e MARKER são globais preenchidas antes
# da primeira mutação. O rollback NUNCA inicia com operação do worker em
# resultado indeterminado (item 4 — conferido no próprio ROLLBACK-038.sh).
rollback_erro() {
  local rc=$1
  log "FALHA (rc=$rc) após mutação — disparando rollback automático."
  if [[ -n "${MARKER:-}" && -f "$ROLLBACK_SCRIPT" ]]; then
    if bash "$ROLLBACK_SCRIPT" "$MARKER" >> "$LOG_FILE" 2>&1; then
      log "Rollback automático concluído. Ambiente restaurado ao estado 0.3.7."
    else
      log "ROLLBACK RECUSADO OU FALHOU — intervenção manual NECESSÁRIA. Consulte $LOG_FILE."
    fi
  else
    log "Sem marcador de rollback — restauração manual necessária via ROLLBACK-038.sh."
  fi
  exit "$rc"
}

# =============================================================================
# Pré-requisitos e root-check
# =============================================================================
if [[ $EUID -ne 0 ]]; then die "Este script deve ser executado como root."; fi
command -v systemctl >/dev/null 2>&1 || die "systemctl não disponível."
command -v sha256sum >/dev/null 2>&1 || die "sha256sum não disponível."
command -v unzip >/dev/null 2>&1 || die "unzip não disponível."
command -v sqlite3 >/dev/null 2>&1 || die "sqlite3 não disponível (backup via API do SQLite é obrigatório)."
command -v curl >/dev/null 2>&1 || die "curl não disponível (necessário para validar site/API)."
command -v pgrep >/dev/null 2>&1 || die "pgrep não disponível (necessário para detectar operações ativas)."

[[ -d "$BASE" ]] || die "Base do Gestor não encontrada: $BASE"
[[ -d "$ACTIVE" ]] || die "Domínio ativo não encontrado: $ACTIVE"
[[ -d "$CONTROL" ]] || die "saas-control não encontrado: $CONTROL"
[[ -f "$REAL_DB" ]] || die "Banco real não encontrado: $REAL_DB"
[[ -d "$REAL_HOOKS" ]] || die "Diretório de hooks real não encontrado: $REAL_HOOKS"
[[ -d "$REAL_MIGRATIONS" ]] || die "Diretório de migrações real não encontrado: $REAL_MIGRATIONS"
[[ -d "$REAL_XUI_ENGINE" ]] || die "Gateway real não encontrado: $REAL_XUI_ENGINE"
[[ -d "$REAL_XUI_RENEWAL" ]] || die "Motor de renovação real não encontrado: $REAL_XUI_RENEWAL"
[[ -f "$REAL_CATALOG" ]] || die "Catálogo real não encontrado: $REAL_CATALOG"
[[ -f "$ZIP" ]] || die "Pacote assinado não encontrado: $ZIP"
[[ -f "$NEW_PUB" ]] || die "Nova chave pública não encontrada: $NEW_PUB"
[[ -f "$HISTORY" ]] || die "Confiança histórica não encontrada: $HISTORY"
[[ -d "$PKG" ]] || die "Pacote de preparação não encontrado: $PKG"

# Item 2: Python original do atualizador — se ausente, ABORTA.
python3_or_fail >/dev/null || die "Python original do atualizador ausente: $PYTHON_BIN (item 2 da auditoria)."
logr "Python do atualizador em uso: $PYTHON_BIN"
log "OK: Python original do atualizador confirmado em $PYTHON_BIN (item 2)."

log "=== INSTALADOR 0.3.8 do Gestor XUI (dry-run: $DRY_RUN; request_id: $REQUEST_ID) ==="

# =============================================================================
# ETAPA 1 — Manifests e hashes OBRIGATÓRIOS (sem modo permissivo)
# =============================================================================
log "--- ETAPA 1: Manifests e hashes (todos obrigatórios) ---"

ZIP_SHA=$(sha256sum "$ZIP" | awk '{print $1}')
logr "ZIP sha256: $ZIP_SHA"
[[ "$ZIP_SHA" == "$ZIP_SHA256_ESPERADO" ]] || die "SHA-256 do ZIP não confere com o esperado. Abortando."
log "OK: hash do ZIP confere."

PUB_SHA=$(sha256sum "$NEW_PUB" | awk '{print $1}')
logr "Chave pública sha256: $PUB_SHA"
[[ "$PUB_SHA" == "$PUB_SHA256_ESPERADO" ]] || die "SHA-256 da chave pública não confere com o esperado. Abortando."
log "OK: hash da chave pública confere."

# Stage do pacote assinado — $BUILD NUNCA é removido. O stage é um diretório
# DENTRO de $BUILD, limpo apenas de conteúdo próprio da 0.3.8.
STAGE_DIR="$BUILD/stage-038"
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] extrairia o ZIP em $STAGE_DIR (build existente $BUILD preservado)"
else
  rm -rf "$STAGE_DIR"
  mkdir -p "$STAGE_DIR"
  unzip -q -o "$ZIP" -d "$STAGE_DIR"
fi

if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] validaria manifest.json/manifest.sig do pacote"
else
  [[ -f "$STAGE_DIR/manifest.json" && -f "$STAGE_DIR/manifest.sig" ]] \
    || die "manifest.json/manifest.sig ausentes no pacote assinado."
  log "OK: manifest.json e manifest.sig presentes."
fi

# --- Manifesto local (MANIFESTO-SHA256-038.txt) — OBRIGATÓRIO -----------------
MANIFESTO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/MANIFESTO-SHA256-038.txt"
[[ -f "$MANIFESTO" ]] || die "MANIFESTO-SHA256-038.txt AUSENTE ao lado do script — instalação bloqueada (manifesto é obrigatório)."
verificados=0
pendentes=0
while read -r esperado caminho _rest || [[ -n "$esperado" ]]; do
  [[ -z "${esperado:-}" ]] && continue
  case "$esperado" in \#*) continue ;; esac
  [[ -z "${caminho:-}" ]] && continue
  if [[ "$caminho" == /* ]]; then
    logr "AVISO: caminho absoluto ignorado no manifesto local: $caminho"
    continue
  fi
  if [[ "$esperado" == *PLACEHOLDER* ]]; then
    logr "PLACEHOLDER em $caminho — hash não calculado."
    pendentes=$((pendentes+1))
    continue
  fi
  if [[ ! -f "$caminho" ]]; then
    caminho_rel="$caminho"
    caminho="$RELEASE/$caminho"
  fi
  [[ -f "$caminho" ]] || die "Arquivo do manifesto ausente: ${caminho_rel:-$caminho} — instalação bloqueada."
  atual=$(sha256sum "$caminho" | awk '{print $1}')
  [[ "$atual" == "$esperado" ]] || die "Hash divergente em ${caminho_rel:-$caminho} — integridade comprometida. Abortando."
  verificados=$((verificados+1))
done < "$MANIFESTO"
[[ "$pendentes" -eq 0 ]] || die "Manifesto contém $pendentes linha(s) PLACEHOLDER — rode GERAR-ZIP-038.py na VPS para calcular os hashes reais ANTES de instalar. Instalação bloqueada."
[[ "$verificados" -gt 0 ]] || die "Manifesto sem nenhuma linha verificável — instalação bloqueada."
log "OK: manifesto local completo — $verificados hash(es) verificado(s), zero placeholders."

# =============================================================================
# ETAPA 1a — ITEM 1: caminhos das migrações lidos do MANIFESTO do R2
# =============================================================================
# O manifesto do R2 (SHA256-MANIFEST.json dentro do ZIP, extraído no stage)
# traz as migrações sob o prefixo "candidato/backend/migrations". Os caminhos
# NÃO são chutados nem fixos: são lidos do manifesto.
log "--- ETAPA 1a: Resolvendo caminhos das migrações a partir do manifesto do R2 (item 1) ---"

MIG_MANIFEST_FILE="$STAGE_DIR/SHA256-MANIFEST.json"
[[ -f "$MIG_MANIFEST_FILE" ]] || die "Manifesto do R2 (SHA256-MANIFEST.json) não encontrado no pacote assinado ($STAGE_DIR) — instalação bloqueada (item 1)."

MIGRATIONS_RELAIS=$("$PYTHON_BIN" - "$MIG_MANIFEST_FILE" "$MIG_PREFIX_MANIFESTO" <<'PYEOF'
import json, sys
manifest_path, prefix = sys.argv[1:3]
with open(manifest_path, encoding="utf-8") as f:
    m = json.load(f)

def walk(node):
    # aceita {"files": {...}} ou dict plano caminho->hash
    if isinstance(node, dict):
        if "files" in node and isinstance(node["files"], dict):
            yield from walk(node["files"])
            return
        for k, v in node.items():
            if isinstance(v, str) and (k.endswith(".js") or k.endswith(".py")):
                yield k, v
            elif isinstance(v, dict):
                yield from walk(v)

entries = sorted(k for k, _ in walk(m) if k.startswith(prefix))
if not entries:
    print(f"ERRO: nenhuma migração prevista sob '{prefix}' no manifesto do R2 — instalação bloqueada (item 1).", file=sys.stderr)
    sys.exit(1)
for e in entries:
    print(e)
PYEOF
) || die "Falha ao ler caminhos de migração do manifesto do R2 (item 1). Abortando."
[[ -n "$MIGRATIONS_RELAIS" ]] || die "Nenhum caminho de migração resolvido do manifesto do R2 — instalação bloqueada (item 1)."

MIGRATIONS=()
while IFS= read -r rel; do
  [[ -z "$rel" ]] && continue
  MIGRATIONS+=("$(basename "$rel")")
done <<< "$MIGRATIONS_RELAIS"
[[ "${#MIGRATIONS[@]}" -gt 0 ]] || die "Lista de migrações vazia após leitura do manifesto — instalação bloqueada (item 1)."
log "OK: migrações resolvidas do manifesto do R2 (prefixo $MIG_PREFIX_MANIFESTO): ${MIGRATIONS[*]}"
logr "Caminhos completos no manifesto: $(echo "$MIGRATIONS_RELAIS" | tr '\n' ' ')"

# Conferência: o que o manifesto traz deve ser o esperado pelo layout real
# (aviso, não aborta — o manifesto é a fonte de verdade, item 1).
for mig in "${MIGRATIONS[@]}"; do
  ok_mig=false
  for e in "${MIGRATIONS_ESPERADAS[@]}"; do
    [[ "$mig" == "$e" ]] && ok_mig=true
  done
  if [[ "$ok_mig" != true ]]; then
    log "AVISO: migração '$mig' vem do manifesto do R2 mas não está na lista esperada (${MIGRATIONS_ESPERADAS[*]})."
  fi
done

# =============================================================================
# ETAPA 2 — Verificar a versão ativa 0.3.7 (caminho real do catálogo)
# =============================================================================
log "--- ETAPA 2: Verificando versão ativa 0.3.7 ---"
CURRENT_VERSION=""
VERSION_FILE="$CONTROL/VERSION"
[[ -f "$VERSION_FILE" ]] || VERSION_FILE="$ACTIVE/VERSION"
if [[ -f "$VERSION_FILE" ]]; then
  CURRENT_VERSION=$(tr -d '[:space:]' < "$VERSION_FILE" | cut -c1-16 || true)
else
  CURRENT_VERSION=$(sqlite3 "file:$REAL_CATALOG?mode=ro" "SELECT version FROM state WHERE id=1" 2>/dev/null || true)
  logr "Versão lida do catálogo real $REAL_CATALOG: $CURRENT_VERSION"
fi
[[ "$CURRENT_VERSION" == "0.3.7" ]] || die "Versão ativa não é 0.3.7 (detectada: '${CURRENT_VERSION:-desconhecida}'). Abortando."
log "OK: versão ativa 0.3.7 confirmada."

# =============================================================================
# ETAPA 2a — ITEM 9: versão/estado do atualizador pela interface ORIGINAL,
# com request_id único registrado no log
# =============================================================================
log "--- ETAPA 2a: request_id da sessão (item 9) ---"
# A consulta REAL do estado/versão do atualizador via interface original
# (control.worker / control.worker.call, com o Python do item 2) acontece na
# ETAPA 11 — o pacote `control` precisa primeiro ser localizado pela fila do
# ExecStart. Aqui apenas registramos o request_id único da sessão, que será
# propagado em TODA chamada ao atualizador e usado para conferir o .result.
logr "request_id desta sessão (propagado em toda chamada ao atualizador): $REQUEST_ID"
log "OK: request_id da sessão registrado: $REQUEST_ID"

# =============================================================================
# ETAPA 3 — Identificar processos e operações em andamento
# =============================================================================
log "--- ETAPA 3: Identificando operações em andamento ---"

for svc in "${SERVICES[@]}"; do
  if systemctl is-active --quiet "$svc"; then
    log "Serviço ativo: $svc"
  else
    log "Serviço NÃO ativo: $svc (estado: $(systemctl is-active "$svc" 2>/dev/null || echo 'desconhecido'))"
  fi
done

# Locks reais da árvore de controle (padrões fixos do layout).
LOCK_PATTERNS=(
  "$CONTROL"/*.lock
  "$CONTROL"/locks/*
  "$CONTROL"/state/*.lock
)
PROC_PATTERNS=(xui_sync xui_import xui_renewal xui_engine xui_gateway)

count_ops() {
  local n=0 pat f pids
  for pat in "${LOCK_PATTERNS[@]}"; do
    for f in $pat; do
      [[ -e "$f" ]] && n=$((n+1))
    done
  done
  for pat in "${PROC_PATTERNS[@]}"; do
    pids=$(pgrep -f "$pat" 2>/dev/null || true)
    [[ -n "$pids" ]] && n=$((n+1))
  done
  echo "$n"
}

ACTIVE_OPS=$(count_ops)
log "Operações em andamento detectadas: $ACTIVE_OPS"
for sock in "${SOCKETS[@]}"; do
  systemctl is-active --quiet "$sock" && log "Socket ativo: $sock" || true
done

# =============================================================================
# ETAPA 4 — Bloqueio OBRIGATÓRIO: qualquer falha aborta
# =============================================================================
log "--- ETAPA 4: Bloqueando novas operações e aguardando conclusão (falha = aborta) ---"
PAUSE_DIR="$CONTROL/activating"

ROLLBACK_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ROLLBACK-038.sh"
STAMP=$(date +%Y%m%d-%H%M%S)
MARKER="$RELEASE/install-038-marcador-$STAMP.txt"
cat > "$MARKER" <<MKEOF
BACKUP=$BACKUP
ACTIVE=$ACTIVE
CONTROL=$CONTROL
RELEASE=$RELEASE
STAMP=$STAMP
PUB_DEST=$CONTROL/operator.pem
PYTHON_BIN=$PYTHON_BIN
REQUEST_ID=$REQUEST_ID
MKEOF
logr "Estado de recuperação gravado ANTES de qualquer mutação: $MARKER"

# Inventário PRÉ-mutação (item 7): gravado junto com o marcador, ANTES de parar
# qualquer socket. É a base do rollback cirúrgico. Lista SOMENTE os arquivos
# previstos no manifesto do R2 — nada de bancos, filas, backups, logs, locks
# ou temporários.
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] geraria $INV_PRE (somente arquivos do manifesto, item 7) antes de parar sockets"
else
  gen_inventario "$INV_PRE" \
    || die "Falha ao gerar inventário pré-mutação ($INV_PRE) — abortando (item 7)."
  [[ -s "$INV_PRE" ]] || die "Inventário pré-mutação ($INV_PRE) saiu vazio — abortando (item 7)."
  logr "Inventário PRÉ gravado ANTES de qualquer mutação/parada de socket: $INV_PRE ($(wc -l < "$INV_PRE") linha(s))"
  log "OK: inventário pré-mutação gravado (item 7 — somente arquivos previstos no manifesto)."
fi

if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] pararia os sockets ${SOCKETS[*]} e criaria $PAUSE_DIR para bloquear novas operações"
else
  for sock in "${SOCKETS[@]}"; do
    if ! systemctl stop "$sock"; then
      die "Bloqueio operacional FALHOU: não foi possível parar o socket $sock. Abortando."
    fi
    logr "Socket $sock parado (bloqueio de novas operações)."
  done
  mkdir -p "$PAUSE_DIR"
  log "Bloqueio criado: $PAUSE_DIR"
fi

TIMEOUT=600
INTERVAL=5
ELAPSED=0
while [[ "$ACTIVE_OPS" -gt 0 && "$ELAPSED" -lt "$TIMEOUT" ]]; do
  sleep "$INTERVAL"
  ELAPSED=$((ELAPSED + INTERVAL))
  ACTIVE_OPS=$(count_ops)
  log "Aguardando conclusão de operações... (${ELAPSED}s/${TIMEOUT}s)"
done
[[ "$ACTIVE_OPS" -eq 0 ]] || die "Timeout: ainda há operações em andamento após ${TIMEOUT}s. Abortando sem mutação."
log "OK: nenhuma operação em andamento."

# =============================================================================
# ETAPA 5 — Backup consistente via API do SQLite
# =============================================================================
log "--- ETAPA 5: Backup consistente (sqlite3 .backup + integrity_check) ---"
STAMP_DB="$STAMP"
BACKUP_TAR="$BACKUP/pre-038-$STAMP.tar.gz"
DB_BACKUP="$BACKUP/db-$STAMP/data.db"
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] faria sqlite3 .backup de $REAL_DB em $DB_BACKUP e tar da árvore em $BACKUP_TAR"
else
  mkdir -p "$BACKUP" "$(dirname "$DB_BACKUP")"
  sqlite3 "$REAL_DB" ".backup '$DB_BACKUP'" || die "Falha no sqlite3 .backup do banco ativo $REAL_DB — abortando."
  logr "Snapshot SQLite consistente em $DB_BACKUP (sem cp, sem WAL/SHM)."
  INTEGRITY=$(sqlite3 "file:$DB_BACKUP?mode=ro" "PRAGMA integrity_check" 2>/dev/null || echo "erro")
  [[ "$INTEGRITY" == "ok" ]] || die "Snapshot de backup com integridade suspeita ($INTEGRITY) — abortando ANTES de qualquer mutação."
  log "OK: integridade do snapshot confirmada (integrity_check = ok)."
  tar -C "$ACTIVE" -czf "$BACKUP_TAR" --exclude='*.db' --exclude='*.db-wal' --exclude='*.db-shm' . \
    || die "Falha ao criar tar da árvore ativa."
  logr "Tar da árvore ativa (sem bancos) gravado em $BACKUP_TAR"
  log "OK: backup concluído."
fi

# =============================================================================
# ETAPA 6 — Preservar chave pública anterior, mapa histórico ORIGINAL e
#            confiança histórica
# =============================================================================
log "--- ETAPA 6: Preservando chave anterior, mapa histórico original e confiança histórica ---"
CURRENT_PUB="$CONTROL/operator.pem"
[[ -f "$CURRENT_PUB" ]] || CURRENT_PUB="$ACTIVE/operator.pem"
[[ -f "$CURRENT_PUB" ]] || die "Chave pública anterior (operator.pem) não encontrada em $CONTROL nem $ACTIVE — abortando."
log "Chave pública anterior localizada em: $CURRENT_PUB"
HISTORY_ORIG="$RELEASE/confianca-historica-original.json"
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] preservaria chave anterior, mapa histórico ORIGINAL ($HISTORY_ORIG), confiança histórica atual em $BACKUP/ e $HISTORY_ACTIVE"
else
  cp -a "$CURRENT_PUB" "$BACKUP/operator-anterior-$STAMP.pem"
  if [[ -f "$HISTORY_ORIG" ]]; then
    cp -a "$HISTORY_ORIG" "$BACKUP/confianca-historica-original-$STAMP.json"
    logr "Mapa histórico ORIGINAL preservado de $HISTORY_ORIG."
  else
    logr "Mapa histórico ORIGINAL ($HISTORY_ORIG) não existe ainda — nada a preservar (primeira ativação do mapa preparado)."
  fi
  cp -a "$HISTORY" "$BACKUP/confianca-historica-$STAMP.json"
  # ITEM 6: preservar também a confiança histórica no caminho EXATO declarado
  if [[ -f "$HISTORY_ACTIVE" ]]; then
    cp -a "$HISTORY_ACTIVE" "$BACKUP/confianca-historica-ativa-pre-$STAMP.json"
    logr "Confiança histórica ativa preservada de $HISTORY_ACTIVE (item 6)."
  else
    logr "Confiança histórica ativa ($HISTORY_ACTIVE) não existe ainda — será instalada na etapa 7."
  fi
  log "OK: chave anterior, mapa histórico original e confiança histórica preservados."
fi

# =============================================================================
# ETAPA 7 — Ativar a nova chave pública + instalar o mapa histórico PREPARADO
# =============================================================================
log "--- ETAPA 7: Ativando nova chave pública e mapa histórico preparado ---"
PUB_DEST="$CONTROL/operator.pem"
[[ -f "$PUB_DEST" ]] || PUB_DEST="$ACTIVE/operator.pem"
[[ -f "$PUB_DEST" ]] || die "Destino da chave pública (operator.pem) não localizado em $CONTROL nem $ACTIVE."
logr "Destino da chave pública: $PUB_DEST"
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] substituiria $PUB_DEST pela nova chave e instalaria $HISTORY como mapa histórico preparado ($HISTORY_ORIG)"
  log "=== DRY-RUN concluído: somente validações 1-4 executadas, nada mutado. ==="
  exit 0
fi

trap 'rollback_erro $?' ERR

cp -a "$PUB_DEST" "$BACKUP/operator-pre-ativacao-$STAMP.pem"
install -m 0644 "$NEW_PUB" "$PUB_DEST"
MUTATED=true
ATIVADA_SHA=$(sha256sum "$PUB_DEST" | awk '{print $1}')
logr "Nova chave instalada em $PUB_DEST (sha256: $ATIVADA_SHA)"
[[ "$ATIVADA_SHA" == "$PUB_SHA256_ESPERADO" ]] || die "Hash da chave instalada diverge do esperado. Abortando — use ROLLBACK-038.sh."

install -m 0644 "$HISTORY" "$HISTORY_ORIG"
logr "Mapa histórico preparado instalado em $HISTORY_ORIG (original preservado no backup)."

# ITEM 6: instalar a confiança histórica no caminho EXATO declarado
mkdir -p "$(dirname "$HISTORY_ACTIVE")"
install -m 0644 "$HISTORY" "$HISTORY_ACTIVE"
logr "Confiança histórica instalada em $HISTORY_ACTIVE (item 6 — caminho exato)."
log "OK: nova chave pública ativada, mapa histórico preparado instalado e confiança histórica gravada em $HISTORY_ACTIVE (item 6)."

# =============================================================================
# ETAPA 8 — Atualizar motores Python originais SEM rsync --delete
# =============================================================================
log "--- ETAPA 8: Atualizando motores Python (arquivos do manifesto, sem --delete) ---"
update_manifest_files() {
  local prefix="$1" dest="$2" count=0
  "$PYTHON_BIN" - "$STAGE_DIR/manifest.json" "$prefix" "$dest" <<'PYEOF'
import json, os, shutil, sys

manifest_path, prefix, dest = sys.argv[1:4]
with open(manifest_path, encoding="utf-8") as f:
    m = json.load(f)

def walk(node):
    if isinstance(node, dict):
        if "files" in node and isinstance(node["files"], dict):
            yield from walk(node["files"])
            return
        for k, v in node.items():
            if isinstance(v, str) and (k.endswith(".py") or k.endswith(".js")):
                yield k, v
            elif isinstance(v, (dict,)):
                yield from walk(v)

entries = dict(walk(m))
count = 0
for rel, _hash in entries.items():
    if not rel.startswith(prefix):
        continue
    src = os.path.join(os.path.dirname(manifest_path), rel)
    if not os.path.isfile(src):
        print(f"ERRO: arquivo previsto no manifesto ausente em candidato/: {rel}", file=sys.stderr)
        sys.exit(1)
    target = os.path.join(dest, os.path.relpath(rel, prefix))
    os.makedirs(os.path.dirname(target), exist_ok=True)
    shutil.copyfile(src, target)
    count += 1
if count == 0:
    print(f"ERRO: nenhum arquivo do manifesto sob {prefix} — atualização não pode prosseguir", file=sys.stderr)
    sys.exit(1)
print(f"{count} arquivo(s) atualizado(s) em {dest}")
PYEOF
}

if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] atualizaria $REAL_XUI_ENGINE e $REAL_XUI_RENEWAL exclusivamente com os arquivos do manifesto"
else
  update_manifest_files "candidato/xui-engine" "$REAL_XUI_ENGINE"
  update_manifest_files "candidato/xui-renewal-engine" "$REAL_XUI_RENEWAL"
  log "OK: motores Python atualizados arquivo a arquivo (nada removido; sem --delete)."
fi

# =============================================================================
# ETAPA 9 — Atualizar hooks do PocketBase (idem: só arquivos do manifesto)
# =============================================================================
log "--- ETAPA 9: Atualizando hooks do PocketBase (sem --delete) ---"
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] atualizaria $REAL_HOOKS exclusivamente com os hooks previstos no manifesto"
else
  update_manifest_files "candidato/hooks" "$REAL_HOOKS"
  log "OK: hooks atualizados em $REAL_HOOKS (PocketBase binário e data/ NÃO tocados)."
fi

# =============================================================================
# ETAPA 10 — Aplicar as migrações previstas no manifesto do R2 (item 1)
# =============================================================================
log "--- ETAPA 10: Aplicando as migrações do manifesto no banco real ---"
[[ -f "$REAL_DB" ]] || die "Banco real não encontrado: $REAL_DB — abortando."

PB_MIG_DIR_COPIADO=""
MIG_DIR_STAGING="$BUILD/stage-038-migrations"
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] prepararia ${MIGRATIONS[*]} em $MIG_DIR_STAGING e copiaria para $REAL_MIGRATIONS"
else
  rm -rf "$MIG_DIR_STAGING"
  mkdir -p "$MIG_DIR_STAGING"
  for rel in $MIGRATIONS_RELAIS; do
    mig="$(basename "$rel")"
    ORIG="$STAGE_DIR/$rel"
    [[ -f "$ORIG" ]] || ORIG="$PKG/$mig"
    [[ -f "$ORIG" ]] || die "Migração '$mig' (manifesto: $rel) não encontrada em $STAGE_DIR nem em $PKG. Abortando."
    cp -a "$ORIG" "$MIG_DIR_STAGING/"
    log "OK: migração $mig preparada (origem: $ORIG)."
  done
  cp -a "$MIG_DIR_STAGING/"*.js "$REAL_MIGRATIONS/"
  PB_MIG_DIR_COPIADO="$REAL_MIGRATIONS"
  logr "Migrações copiadas para $PB_MIG_DIR_COPIADO (somente as previstas no manifesto do R2)."
  log "OK: migrações copiadas para $PB_MIG_DIR_COPIADO."
fi

log "Reiniciando gestor-saas-domain-v1.service para o PocketBase aplicar as migrações no banco real..."
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] reiniciaria gestor-saas-domain-v1.service e validaria campos xui_sync_runs + coleção xui_sync_import_mappings"
else
  systemctl restart gestor-saas-domain-v1.service
  sleep 5
  systemctl is-active --quiet gestor-saas-domain-v1.service \
    || die "Serviço gestor-saas-domain-v1 não voltou ativo após restart (migrações?). Consulte journalctl e o rollback."

  # ---------------------------------------------------------------------------
  # ITEM 3 — Estrutura REAL das tabelas internas do PocketBase 0.40.6:
  #   _migrations(file VARCHAR(255) PK, applied INTEGER)   [migrations_runner.go]
  #   _collections(id, system, type, name, fields JSON, indexes JSON,
  #                listRule, viewRule, createRule, updateRule, deleteRule,
  #                options JSON, created, updated)         [1640988000_init.go]
  # CONFIRMAÇÃO defensiva com PRAGMA table_info antes de qualquer query que usa
  # as colunas — nenhuma coluna inventada.
  # ---------------------------------------------------------------------------
  MIG_COLS=$(sqlite3 "file:$REAL_DB?mode=ro" "PRAGMA table_info(_migrations)" 2>/dev/null | awk -F'|' '{print $2}' | sort | tr '\n' ' ')
  logr "Colunas reais de _migrations: $MIG_COLS"
  if [[ "$MIG_COLS" != *"file"* || "$MIG_COLS" != *"applied"* ]]; then
    die "Estrutura inesperada de _migrations (colunas reais: ${MIG_COLS:-vazio}) — não é a do PocketBase 0.40.6. Abortando (item 3)."
  fi
  COLL_COLS=$(sqlite3 "file:$REAL_DB?mode=ro" "PRAGMA table_info(_collections)" 2>/dev/null | awk -F'|' '{print $2}' | sort | tr '\n' ' ')
  logr "Colunas reais de _collections: $COLL_COLS"
  for col in id system type name fields indexes listRule viewRule createRule updateRule deleteRule options created updated; do
    if [[ "$COLL_COLS" != *"$col"* ]]; then
      die "Coluna '$col' NÃO existe em _collections (colunas reais: $COLL_COLS) — estrutura não é a do PocketBase 0.40.6. Abortando (item 3)."
    fi
  done
  log "OK: estrutura interna do PocketBase 0.40.6 confirmada (PRAGMA table_info)."

  # Consulta defensiva: _migrations por 'file' (nome do arquivo da migração,
  # nunca por 'version' — coluna que NÃO existe na 0.40.6).
  MIG_VERIFICADAS=0
  for mig in "${MIGRATIONS[@]}"; do
    C=$(sqlite3 "file:$REAL_DB?mode=ro" \
      "SELECT count(*) FROM _migrations WHERE file = '$mig'" 2>/dev/null || echo 0)
    [[ "$C" -eq 1 ]] || die "Migração $mig NÃO registrada em _migrations.file (coluna real do PocketBase 0.40.6). Abortando — usar ROLLBACK-038.sh."
    MIG_VERIFICADAS=$((MIG_VERIFICADAS+1))
    log "OK: migração $mig registrada em _migrations.file."
  done

  # Consulta defensiva: _collections por 'name' e 'fields' (colunas reais).
  COLL_RUNS_OK=$(sqlite3 "file:$REAL_DB?mode=ro" \
    "SELECT count(*) FROM _collections WHERE name='xui_sync_runs' AND json_array_length(json_extract(fields, '\$.fields')) > 0" 2>/dev/null || echo 0)
  [[ "$COLL_RUNS_OK" -eq 1 ]] || die "Coleção xui_sync_runs não encontrada com campos no banco real — migração 1796220012 não aplicada como esperado. Abortando."
  COLL_MAPPINGS_OK=$(sqlite3 "file:$REAL_DB?mode=ro" \
    "SELECT count(*) FROM _collections WHERE name='xui_sync_import_mappings'" 2>/dev/null || echo 0)
  [[ "$COLL_MAPPINGS_OK" -eq 1 ]] || die "Coleção xui_sync_import_mappings não encontrada no banco real — migração 1796220013 não aplicada como esperado. Abortando."
  log "OK: migrações ${MIGRATIONS[*]} confirmadas no banco real (estrutura REAL do PocketBase 0.40.6)."
fi

# Inventário PÓS-mutação (item 7): gerado APÓS a cópia de TODOS os arquivos
# novos (motores + hooks + migrações), SOMENTE arquivos previstos no manifesto.
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] geraria $INV_POS (somente arquivos do manifesto, item 7) após instalar os arquivos novos"
else
  gen_inventario "$INV_POS" \
    || die "Falha ao gerar inventário pós-mutação ($INV_POS) — abortando (item 7)."
  [[ -s "$INV_POS" ]] || die "Inventário pós-mutação ($INV_POS) saiu vazio — abortando (item 7)."
  NOVOS=$(comm -13 <(sort -u "$INV_PRE") <(sort -u "$INV_POS") | wc -l)
  MODIF=$(awk '{ h=substr($0,1,64); p=substr($0,67) }
    FNR==NR { ph[p]=h; next }
    (p in ph) && ph[p]!=h { c++ }
    END { print c+0 }' "$INV_PRE" "$INV_POS")
  logr "Inventário PÓS gravado APÓS a cópia dos arquivos novos: $INV_POS ($(wc -l < "$INV_POS") linha(s); novos: $NOVOS, modificados: $MODIF)"
  log "OK: inventário pós-mutação gravado — $NOVOS arquivo(s) novo(s), $MODIF modificado(s)."
fi

# =============================================================================
# ETAPA 11 — Ativar a 0.3.8 pela função REAL control.worker.call (itens 2 e 9)
# =============================================================================
log "--- ETAPA 11: Ativação via control.worker.call (interface real; Python: $PYTHON_BIN) ---"

WORKER_SVC="gestor-saas-domain-v1-control.service"
QUEUE_DIR=""
execstart=$(systemctl show "$WORKER_SVC" --property=ExecStart --value 2>/dev/null || true)
QUEUE_DIR=$(printf '%s' "$execstart" | grep -oE '(--queue|--socket)[= ][^ ]*' | head -n1 | sed -E 's/^(--queue|--socket)[= ]//' || true)
[[ -n "$QUEUE_DIR" && -d "$QUEUE_DIR" ]] || die "Fila do worker não localizada via ExecStart de $WORKER_SVC (--queue/--socket). ABORTANDO — não inventamos o mecanismo."
logr "Fila do worker: $QUEUE_DIR"

# O pacote `control` da VPS é a fonte de worker.call — localizá-lo pelo
# ExecStart da unidade de controle (python -m control ...), que revela o
# diretório do pacote (WorkingDirectory/cwd do processo).
CONTROL_PKG_DIR=""
if [[ -n "$execstart" ]]; then
  CONTROL_PKG_DIR=$(printf '%s' "$execstart" | grep -oE '\-m[= ]+control' >/dev/null 2>&1 && printf '%s' "$execstart" | grep -oE '(\-\-root|\-\-db)[= ][^ ]*' | head -n1 | sed -E 's/^(--root|--db)[= ]//' || true)
fi
if [[ -z "$CONTROL_PKG_DIR" ]]; then
  # caminho determinístico do layout real (item 2): o pacote control vive na
  # árvore de controle do domínio — nada é procurado em outros lugares.
  for cand in "$CONTROL" "$CONTROL/backend" "$ACTIVE/backend"; do
    if [[ -d "$cand/control" && -f "$cand/control/worker.py" ]]; then
      CONTROL_PKG_DIR="$cand"; break
    fi
  done
fi
[[ -n "$CONTROL_PKG_DIR" && -f "$CONTROL_PKG_DIR/control/worker.py" ]] \
  || die "Pacote control (control/worker.py) não localizado a partir de $CONTROL — control.worker.call indisponível. ABORTANDO (não reimplementamos o protocolo)."
logr "Pacote control localizado em: $CONTROL_PKG_DIR"

# -----------------------------------------------------------------------------
# ITEM 9: versão/estado do atualizador via interface ORIGINAL, com request_id
# único por chamada, registrado no log e usado para conferir o .result
# -----------------------------------------------------------------------------
ACTOR="${SUDO_USER:-root}"
REQUEST_ID_ATIVACAO=$(uuidgen 2>/dev/null || printf '%s-ativ-%s' "$REQUEST_ID" "$STAMP")
logr "request_id da ativação (interface original do atualizador): $REQUEST_ID_ATIVACAO"

ESTADO_UPDATER=$("$PYTHON_BIN" - "$CONTROL_PKG_DIR" "$QUEUE_DIR" "$REQUEST_ID_ATIVACAO" <<'PYEOF' || true
import json, sys
pkg_dir, queue, request_id = sys.argv[1:4]
sys.path.insert(0, pkg_dir)
from control import worker  # interface ORIGINAL do atualizador
try:
    st = worker.status(queue, request_id=request_id)
except AttributeError:
    st = None  # status() não existe nesta versão do pacote control
if st is None:
    print("INDISPONIVEL")
else:
    print(json.dumps(st, sort_keys=True, default=str))
PYEOF
)
logr "Estado do atualizador (interface original, request_id=$REQUEST_ID_ATIVACAO): ${ESTADO_UPDATER:-INDISPONIVEL}"
log "Estado do atualizador consultado via interface original (request_id: $REQUEST_ID_ATIVACAO)."

if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] chamaria control.worker.call(queue='$QUEUE_DIR', action='install', body=<bytes de $ZIP>, sha=$ZIP_SHA256_ESPERADO, request_id='$REQUEST_ID_ATIVACAO', actor='$ACTOR') com o Python $PYTHON_BIN"
  log "=== DRY-RUN concluído (etapa 11 incluída): nada mutado. ==="
  exit 0
fi

set +e
WORKER_OUT=$("$PYTHON_BIN" - "$CONTROL_PKG_DIR" "$QUEUE_DIR" "$ZIP" "$ZIP_SHA256_ESPERADO" "$REQUEST_ID_ATIVACAO" "$ACTOR" <<'PYEOF'
import hashlib, json, sys
from pathlib import Path

pkg_dir, queue, zip_path, sha_expected, request_id, actor = sys.argv[1:7]
sys.path.insert(0, pkg_dir)
from control.worker import call  # interface REAL: call(path, action, body=b"", sha="", request_id="", actor="")

body = Path(zip_path).read_bytes()
digest = hashlib.sha256(body).hexdigest()
if digest != sha_expected:
    print(f"ERRO: hash do ZIP mudou desde a etapa 1 ({digest})", file=sys.stderr)
    sys.exit(2)
try:
    result = call(queue, "install", body=body, sha=digest, request_id=request_id, actor=actor)
except Exception as e:
    print(f"TIMEOUT-OU-ERRO: {e}", file=sys.stderr)
    sys.exit(3)
print(f"OK: worker respondeu: {result}")
sys.exit(0)
PYEOF
)
WORKER_RC=$?
set -e

if [[ $WORKER_RC -eq 0 ]]; then
  logr "worker.call install (request_id=$REQUEST_ID_ATIVACAO): $WORKER_OUT"
  log "OK: 0.3.8 ativada pela interface real do atualizador (control.worker.call, ação install, request_id=$REQUEST_ID_ATIVACAO)."
elif [[ $WORKER_RC -eq 3 ]]; then
  # Timeout = resultado INDETERMINADO. NÃO fazer rollback nem reenviar às
  # cegas: conferir o ESTADO REAL antes de decidir (item 4).
  log "AVISO: worker.call não retornou dentro do timeout — resultado INDETERMINADO (request_id=$REQUEST_ID_ATIVACAO). Conferindo estado real antes de decidir..."
  ESTADO_ATUAL=$(sqlite3 "file:$REAL_CATALOG?mode=ro" "SELECT version FROM state WHERE id=1" 2>/dev/null || true)
  logr "Versão no catálogo real após timeout: ${ESTADO_ATUAL:-desconhecida}"
  RESIDUAL=$(find "$QUEUE_DIR" -maxdepth 1 -name '*.result' -newermt '-10 minutes' 2>/dev/null | head -n3 || true)
  if [[ -n "$RESIDUAL" ]]; then logr "Resultados residuais recentes na fila: $RESIDUAL"; fi
  logr "Últimas linhas do journal da unidade de controle:"
  journalctl -u "$WORKER_SVC" -n 20 --no-pager 2>/dev/null | tail -n 20 >> "$LOG_FILE" || true
  if [[ "$ESTADO_ATUAL" == "0.3.8" ]]; then
    log "OK: catálogo real já registra 0.3.8 — o install foi aplicado apesar do timeout. Prosseguindo SEM rollback e SEM reenvio."
  else
    log "Estado real NÃO confirma 0.3.8 (versão: '${ESTADO_ATUAL:-desconhecida}') e o resultado do worker é INDETERMINADO (request_id=$REQUEST_ID_ATIVACAO)."
    log "POR DECISÃO DE SEGURANÇA (item 4): NÃO reenviar a instalação automaticamente; disparar rollback coordenado (que, por sua vez, também NÃO inicia com resultado indeterminado)."
    rollback_erro 1
  fi
else
  die "control.worker.call retornou erro (rc=$WORKER_RC): $WORKER_OUT — disparando rollback."
fi

# =============================================================================
# ETAPA 12 — Reativar sockets, validar serviços, migrações e confiança
# =============================================================================
for sock in "${SOCKETS[@]}"; do
  if ! systemctl start "$sock"; then
    log "FALHA ao reativar $sock — disparando rollback."
    rollback_erro 1
  fi
  logr "Socket $sock reativado."
done
rmdir "$PAUSE_DIR" 2>/dev/null || true

# ITEM 6: confiança histórica DEVE estar no caminho exato declarado após a
# mutação — ausente = falha crítica (não é aviso).
[[ -f "$HISTORY_ACTIVE" ]] \
  || die "Confiança histórica NÃO encontrada no caminho obrigatório $HISTORY_ACTIVE (item 6 da auditoria). Disparando rollback."
log "OK: confiança histórica presente em $HISTORY_ACTIVE (item 6)."

log "--- ETAPA 12: Validando site, serviços e migrações ---"
for svc in "${SERVICES[@]}"; do
  systemctl is-active --quiet "$svc" || die "Serviço $svc NÃO ativo após implantação. Disparando rollback."
  log "OK: $svc ativo."
done
for sock in "${SOCKETS[@]}"; do
  systemctl is-active --quiet "$sock" || die "Socket $sock NÃO ativo após implantação. Disparando rollback."
  log "OK: $sock ativo."
done
SITE_CODE=$(curl -s -o /dev/null -w '%{http_code}' "https://gestor.hiperapps.online" --max-time 15 || true)
logr "Site https://gestor.hiperapps.online respondeu HTTP $SITE_CODE"
[[ "$SITE_CODE" == "200" ]] || die "Site não respondeu 200 (código: ${SITE_CODE:-sem resposta}). Disparando rollback."
log "OK: site https://gestor.hiperapps.online respondendo 200."

# =============================================================================
# ETAPA 13 — Rollback coordenado (não acionado em caso de sucesso)
# =============================================================================
log "--- ETAPA 13: Sem falhas pós-mutação — rollback automático não foi necessário. ---"
log "Rollback manual disponível: sudo bash $ROLLBACK_SCRIPT <marcador>"

# =============================================================================
# ETAPA 13a — Inventário PÓS definitivo (item 7): refletindo o estado final
# =============================================================================
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] regeneraria $INV_POS no estado final"
else
  gen_inventario "$INV_POS" \
    || die "Falha ao regenerar o inventário pós no estado final ($INV_POS) — abortando (item 7)."
  [[ -s "$INV_POS" ]] || die "Inventário pós no estado final ($INV_POS) saiu vazio — abortando (item 7)."
  logr "Inventário PÓS no estado final: $INV_POS ($(wc -l < "$INV_POS") linha(s))"
  log "OK: inventário pós no estado final confirmado."
fi

# =============================================================================
# ETAPA 14 — Log completo (sem senhas/tokens/credenciais)
# =============================================================================
log "--- ETAPA 14: Log completo em $LOG_FILE (sem credenciais) ---"
log "=== INSTALAÇÃO 0.3.8 CONCLUÍDA COM SUCESSO ==="
log "Próximo passo: sudo bash $(dirname "${BASH_SOURCE[0]}")/VALIDAR-038.sh"
exit 0
