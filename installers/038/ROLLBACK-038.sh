#!/usr/bin/env bash
# =============================================================================
# ROLLBACK-038.sh — Rollback coordenado da atualização 0.3.8 do Gestor XUI
# Projeto: github.com/hipertv/tuti (NÃO recriar o projeto)
# Uso:   sudo bash ROLLBACK-038.sh <marcador>
#        (marcador = arquivo gerado pelo INSTALAR-038.sh em $RELEASE)
#
# Correções da auditoria (rodada 0.0.31) aplicadas nesta revisão:
#   Item 2 — TODAS as invocações Python usam o binário ORIGINAL do atualizador
#           (/opt/gestor-saas-multiagente/domain-v1/saas-control/python/bin/python).
#           Ausente = ABORTA (sem fallback para python3 do sistema).
#   Item 3 — Estrutura REAL das tabelas internas do PocketBase 0.40.6 confirmada
#           com PRAGMA table_info ANTES de qualquer consulta às tabelas
#           internas (_migrations: file/applied; _collections: name/fields/...).
#           Nada de colunas inventadas (ex.: a inexistente "version").
#   Item 4 — NENHUMA mutação de recuperação começa com operação do worker em
#           resultado INDETERMINADO: o estado real é consultado pela interface
#           ORIGINAL do atualizador (control.worker.status via request_id do
#           marcador). Indeterminado (sem .result) = ABORTA com mensagem PT-BR.
#   Item 5 — Qualquer falha em restauração de arquivos ou bancos ABORTA
#           imediatamente (set -e; sem fallback degradado; sem avisos que
#           deixem continuar).
#   Item 6 — Confiança histórica restaurada EXATAMENTE em
#           domain-v1/saas-control/confianca-historica.json.
#   Item 7 — Inventários pré/pós listam SOMENTE arquivos previstos no manifesto
#           do R2 — sem bancos, filas, backups ou transitórios (o INSTALAR já
#           grava assim; aqui apenas se recusa a usar inventário inválido).
#   Item 8 — SEM modo degradado: sem inventários válidos, o rollback SE RECUSA
#           a rodar (mensagem PT-BR clara). Sem quiescência, idem.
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
# ITEM 6: caminho EXATO da confiança histórica (não outro)
HISTORY_ACTIVE="$ACTIVE/saas-control/confianca-historica.json"
# ITEM 2: Python ORIGINAL do atualizador (sem fallback para python3 do sistema)
PYTHON_BIN="$CONTROL/python/bin/python"
# ITEM 1: migrações resolvidas do MANIFESTO do R2 (candidato/backend/migrations)
MIG_PREFIX_MANIFESTO="candidato/backend/migrations"

SERVICES=(gestor-saas-domain-v1.service gestor-saas-domain-v1-control.service)
SOCKETS=(gestor-xui-gateway.socket gestor-xui-renewal.socket)

if [[ $EUID -ne 0 ]]; then
  echo "ERRO: este script deve ser executado como root." >&2
  exit 1
fi

MARKER="${1:-}"
[[ -n "$MARKER" && -f "$MARKER" ]] || {
  echo "ERRO: informe o marcador gerado pelo INSTALAR-038.sh." >&2
  echo "Uso: sudo bash ROLLBACK-038.sh <arquivo-marcador>" >&2
  ls -1 "${0%/*}"/install-038-marcador-*.txt 2>/dev/null || true
  exit 1
}

# shellcheck disable=SC1090
source "$MARKER"
log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
: "${BACKUP:?BACKUP não definido no marcador}"
: "${ACTIVE:?ACTIVE não definido no marcador}"
: "${STAMP:?STAMP não definido no marcador}"
: "${PUB_DEST:?PUB_DEST não definido no marcador}"
# request_id da ativação (item 9 do INSTALAR) é usado para consultar o estado
# real da operação do worker via interface ORIGINAL (item 4).
: "${REQUEST_ID_ATIVACAO:=}"

log "=== ROLLBACK 0.3.8 (stamp $STAMP; request_id da ativação: ${REQUEST_ID_ATIVACAO:-n/a}) ==="

# ----------------------------------------------------------------------------
# 0. ITEM 2 — Python ORIGINAL do atualizador: sem ele, ABORTA
# ----------------------------------------------------------------------------
if [[ ! -x "$PYTHON_BIN" ]]; then
  log "ERRO CRÍTICO: Python original do atualizador AUSENTE: $PYTHON_BIN (item 2)."
  log "O rollback NÃO prossegue sem o binário da interface original do atualizador."
  exit 1
fi
log "OK: Python original do atualizador confirmado: $PYTHON_BIN (item 2)."

# ----------------------------------------------------------------------------
# 0a. ITEM 4 — NUNCA iniciar rollback com operação do worker em resultado
#     INDETERMINADO. A consulta usa a interface ORIGINAL do atualizador
#     (control.worker.status), com o Python do item 2 e o request_id da
#     ativação. Indeterminado = ABORTA (mensagem PT-BR), antes de QUALQUER
#     mutação de recuperação.
# ----------------------------------------------------------------------------
QUEUE_DIR=""
WORKER_SVC="gestor-saas-domain-v1-control.service"
execstart=$(systemctl show "$WORKER_SVC" --property=ExecStart --value 2>/dev/null || true)
if [[ -n "$execstart" ]]; then
  QUEUE_DIR=$(printf '%s' "$execstart" | grep -oE '(--queue|--socket)[= ][^ ]*' | head -n1 | sed -E 's/^(--queue|--socket)[= ]//' || true)
fi
[[ -n "$QUEUE_DIR" && -d "$QUEUE_DIR" ]] || {
  log "ERRO CRÍTICO: fila do worker não localizada via ExecStart de $WORKER_SVC (item 4)."
  log "Sem a fila não é possível consultar o estado real da operação — rollback RECUSADO."
  exit 1
}
log "Fila do worker localizada: $QUEUE_DIR"

CONTROL_PKG_DIR=""
if [[ -n "$execstart" ]]; then
  CONTROL_PKG_DIR=$(printf '%s' "$execstart" | grep -oE '(\-\-root|\-\-db)[= ][^ ]*' | head -n1 | sed -E 's/^(--root|--db)[= ]//' || true)
fi
if [[ -z "$CONTROL_PKG_DIR" ]]; then
  for cand in "$CONTROL" "$CONTROL/backend" "$ACTIVE/backend"; do
    if [[ -d "$cand/control" && -f "$cand/control/worker.py" ]]; then
      CONTROL_PKG_DIR="$cand"; break
    fi
  done
fi
[[ -n "$CONTROL_PKG_DIR" && -f "$CONTROL_PKG_DIR/control/worker.py" ]] || {
  log "ERRO CRÍTICO: pacote control (control/worker.py) não localizado a partir de $CONTROL (item 4)."
  log "Sem a interface original do atualizador não é possível conferir o estado da operação — rollback RECUSADO."
  exit 1
}
log "Pacote control localizado em: $CONTROL_PKG_DIR"

# Consulta o estado REAL da operação da ativação pela interface original.
if [[ -n "$REQUEST_ID_ATIVACAO" ]]; then
  ESTADO_OP=$("$PYTHON_BIN" - "$CONTROL_PKG_DIR" "$QUEUE_DIR" "$REQUEST_ID_ATIVACAO" <<'PYEOF' || true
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
  log "Estado da operação (interface original, request_id=$REQUEST_ID_ATIVACAO): ${ESTADO_OP:-INDISPONIVEL}"
  # Indeterminado: interface indisponível OU nenhum .result correspondente ao
  # request_id — o rollback NÃO CONTINUA às cegas (item 4).
  if [[ -z "${ESTADO_OP:-}" || "$ESTADO_OP" == "INDISPONIVEL" ]]; then
    log "ERRO CRÍTICO (item 4): estado da operação do worker INDETERMINADO (request_id=$REQUEST_ID_ATIVACAO, sem .result na interface original)."
    log "ABORTANDO O ROLLBACK. Nenhuma mutação de recuperação foi feita."
    log "Ação humana necessária: confirme manualmente o resultado da operação (arquivo .result na fila $QUEUE_DIR para o request_id) antes de qualquer recuperação."
    exit 1
  fi
  # Se a interface respondeu, mas o resultado não indica conclusão, também aborta.
  if printf '%s' "$ESTADO_OP" | grep -qiE 'indeterminado|pending|timeout|sem.result|sem_result'; then
    log "ERRO CRÍTICO (item 4): operação do worker ainda sem resultado conclusivo (request_id=$REQUEST_ID_ATIVACAO)."
    log "ABORTANDO O ROLLBACK. Nenhuma mutação de recuperação foi feita."
    exit 1
  fi
  log "OK (item 4): estado da operação determinado pela interface original — rollback pode iniciar."
else
  log "AVISO (item 4): request_id da ativação não registrado no marcador — o INSTALAR que gerou este marcador é anterior à revisão 0.0.31."
  log "POR SEGURANÇA (item 4): rollback RECUSADO — gere um novo marcador executando o INSTALAR-038.sh revisado."
  exit 1
fi

# ----------------------------------------------------------------------------
# 1. Quiescência: parar sockets/serviços e aguardar não haver operações.
#    SEM quiescência confirmada o rollback SE RECUSA a continuar (item 8 —
#    nada de "prosseguir só com arquivos").
# ----------------------------------------------------------------------------
for svc in "${SERVICES[@]}"; do
  systemctl stop "$svc" 2>/dev/null || true
done
for sock in "${SOCKETS[@]}"; do
  systemctl stop "$sock" 2>/dev/null || true
done

QUIET=false
TIMEOUT=300; INTERVAL=5; ELAPSED=0
while [[ "$ELAPSED" -lt "$TIMEOUT" ]]; do
  QUIET=true
  for pat in xui_sync xui_import xui_renewal; do
    if pgrep -f "$pat" >/dev/null 2>&1; then QUIET=false; fi
  done
  # lsof/fuser: nenhum processo com o banco ou o catálogo aberto
  if command -v lsof >/dev/null 2>&1; then
    lsof "$REAL_DB" >/dev/null 2>&1 && QUIET=false
    lsof "$REAL_CATALOG" >/dev/null 2>&1 && QUIET=false
  fi
  if command -v fuser >/dev/null 2>&1; then
    fuser "$REAL_DB" >/dev/null 2>&1 && QUIET=false
    fuser "$REAL_CATALOG" >/dev/null 2>&1 && QUIET=false
  fi
  $QUIET && break
  sleep "$INTERVAL"; ELAPSED=$((ELAPSED+INTERVAL))
  log "Aguardando quiescência (${ELAPSED}s)..."
done
if [[ "$QUIET" != true ]]; then
  log "ERRO CRÍTICO: quiescência não confirmada em ${TIMEOUT}s — operações ainda em execução (item 8)."
  log "ABORTANDO O ROLLBACK. Nenhuma restauração foi iniciada. Reexecute quando a quiescência for confirmada."
  exit 1
fi
log "OK: quiescência confirmada (nenhuma operação com banco/catálogo aberto)."

# ----------------------------------------------------------------------------
# 2. Inventários pré/pós (item 7): SOMENTE arquivos previstos no manifesto do
#    R2. SEM inventários VÁLIDOS o rollback SE RECUSA a rodar (item 8 — nada de
#    modo degradado via tar -tzf).
# ----------------------------------------------------------------------------
: "${RELEASE:=$BASE/release-038-TBD8N5ur}"
[[ -d "$RELEASE" ]] || RELEASE="$(dirname "$MARKER")"
INV_PRE="$RELEASE/inventario-pre-038.txt"
INV_POS="$RELEASE/inventario-pos-038.txt"

inventario_valido() {
  local f="$1"
  [[ -s "$f" ]] || return 1
  # formato "<64hex>  <caminho-relativo-a-domain-v1>" e sem linhas de bancos,
  # filas, backups ou transitórios (item 7 — nada operacional)
  while IFS= read -r linha; do
    [[ "$linha" =~ ^[0-9a-f]{64}[[:space:]]+.+ ]] || return 1
    rel=$(printf '%s' "$linha" | sed -E 's/^[0-9a-f]{64}[[:space:]]+//')
    case "$rel" in
      *.db|*.db-wal|*.db-shm|*.sqlite|*.sqlite-wal|*.sqlite-shm|*.sqlite-journal) return 1 ;;
      *.ready|*.result|*.lock|*.log|*.tmp|*.bak|*.pid|*.swp) return 1 ;;
    esac
  done < "$f"
  return 0
}

if ! inventario_valido "$INV_PRE" || ! inventario_valido "$INV_POS"; then
  log "ERRO CRÍTICO (item 8): inventários pré/pós ausentes, vazios ou com formato inválido em $RELEASE."
  log "SEM modo degradado: o rollback SE RECUSA a rodar sem inventários válidos."
  log "Reexecute o INSTALAR-038.sh revisado (que grava os inventários) e, se necessário, um novo rollback a partir do novo marcador."
  exit 1
fi
log "OK (item 7): inventários pré/pós válidos e restritos aos arquivos previstos no manifesto."

# Classificação cirúrgica a partir dos dois inventários (linhas "<64hex>  <rel>"):
#   NOVOS       = caminho presente só no PÓS (não existia no pré)  -> remover
#   MODIFICADOS = caminho presente nos DOIS com hash divergente    -> restaurar
MODIFICADOS="$RELEASE/restaurar-modificados-038.txt"
NOVOS="$RELEASE/remover-novos-038.txt"
awk '{ h=substr($0,1,64); p=substr($0,67) }
  FNR==NR { pre[p]=h; next }
  { if ((p in pre) && pre[p]!=h) print p }' "$INV_PRE" "$INV_POS" > "$MODIFICADOS"
awk '{ h=substr($0,1,64); p=substr($0,67) }
  FNR==NR { pre[p]=h; next }
  { if (!(p in pre)) print p }' "$INV_PRE" "$INV_POS" > "$NOVOS"
N_MODIF=$(wc -l < "$MODIFICADOS")
N_NOVOS=$(wc -l < "$NOVOS")
log "Inventários pré/pós carregados: $N_MODIF arquivo(s) modificado(s), $N_NOVOS novo(s)."

BACKUP_TAR="$BACKUP/pre-038-$STAMP.tar.gz"

# ----------------------------------------------------------------------------
# 3. ITEM 5 — Restaurar ARQUIVOS modificados a partir do backup.
#    Qualquer falha de restauração ABORTA imediatamente (sem aviso que deixe
#    continuar).
# ----------------------------------------------------------------------------
if [[ ! -f "$BACKUP_TAR" ]]; then
  log "ERRO CRÍTICO (item 5): tar de backup não encontrado: $BACKUP_TAR — restauração IMPOSSÍVEL."
  exit 1
fi
if [[ -s "$MODIFICADOS" ]]; then
  log "Restaurando $N_MODIF arquivo(s) MODIFICADO(S) a partir de $BACKUP_TAR (restauração SELETIVA)..."
  # restaura APENAS os caminhos modificados — nada além do previsto (item 12)
  # ITEM 5: falha aqui é FATAL (set -e) — nada de fallback degradado.
  tar -xzf "$BACKUP_TAR" -C "$ACTIVE" --files-from="$MODIFICADOS"
  log "OK: arquivos modificados restaurados do backup (somente os previstos nos inventários)."
else
  log "OK: nenhum arquivo modificado a restaurar (pós == pré em hashes)."
fi

# ----------------------------------------------------------------------------
# 4. Remover EXCLUSIVAMENTE os arquivos NOVOS introduzidos pela 0.3.8
# ----------------------------------------------------------------------------
REMOVIDOS=0
if [[ -s "$NOVOS" ]]; then
  log "Removendo $N_NOVOS arquivo(s) NOVO(s) da 0.3.8 (classificados pelos inventários pré/pós)..."
  while IFS= read -r rel; do
    [[ -z "$rel" ]] && continue
    # segurança: só remove dentro da árvore ativa, nunca fora dela
    case "$rel" in
      ..*|/*) log "AVISO: caminho suspeito ignorado: $rel"; continue ;;
    esac
    tgt="$ACTIVE/$rel"
    if [[ -f "$tgt" ]]; then
      rm -f "$tgt"
      REMOVIDOS=$((REMOVIDOS+1))
      log "removido (novo da 0.3.8): $rel"
    fi
  done < "$NOVOS"
  log "OK: $REMOVIDOS arquivo(s) novo(s) da 0.3.8 removido(s)."
else
  log "OK: nenhum arquivo NOVO a remover (pós == pré em caminhos)."
fi
# ITEM 5: qualquer arquivo da lista de MODIFICADOS que não pôde ser restaurado
# pelo tar (p.ex. ausente no tar) é FALHA CRÍTICA — nunca aviso que deixe
# continuar com componente incompleto.
while IFS= read -r rel; do
  [[ -z "$rel" ]] && continue
  if [[ ! -f "$ACTIVE/$rel" ]]; then
    log "ERRO CRÍTICO (item 5): arquivo modificado NÃO restaurado (ausente do tar e da árvore): $rel."
    log "ABORTANDO O ROLLBACK — recuperação incompleta não é aceitável."
    exit 1
  fi
done < "$MODIFICADOS"

# ----------------------------------------------------------------------------
# 5. Migrações (itens 3 e 11): reverter EXATAMENTE o que as migrações do
#    manifesto criam. A lista vem do MANIFESTO do R2 (item 1). A estrutura real
#    de _migrations e _collections é confirmada com PRAGMA table_info antes de
#    qualquer consulta (item 3 — nada de colunas inventadas).
# ----------------------------------------------------------------------------
MIG_MANIFEST_FILE="$RELEASE/../stage-038/SHA256-MANIFEST.json"
[[ -f "$MIG_MANIFEST_FILE" ]] || MIG_MANIFEST_FILE="$(dirname "$MARKER")/../stage-038/SHA256-MANIFEST.json"
if [[ ! -f "$MIG_MANIFEST_FILE" ]]; then
  # Fallback determinístico: stage do INSTALAR ($BUILD/stage-038), se existir
  for cand in /var/tmp/gestor038-build.9uCVIQ2n/stage-038 "$BASE/preparacao-038-r2-nQJa1IZg"; do
    if [[ -f "$cand/SHA256-MANIFEST.json" ]]; then
      MIG_MANIFEST_FILE="$cand/SHA256-MANIFEST.json"; break
    fi
  done
fi
[[ -f "$MIG_MANIFEST_FILE" ]] || {
  log "ERRO CRÍTICO (item 1): manifesto do R2 (SHA256-MANIFEST.json) não encontrado — migrações não podem ser resolvidas."
  log "ABORTANDO O ROLLBACK antes de qualquer mutação."
  exit 1
}

MIGRATIONS_RELAIS=$("$PYTHON_BIN" - "$MIG_MANIFEST_FILE" "$MIG_PREFIX_MANIFESTO" <<'PYEOF'
import json, sys
manifest_path, prefix = sys.argv[1:3]
with open(manifest_path, encoding="utf-8") as f:
    m = json.load(f)

def walk(node):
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
    print(f"ERRO: nenhuma migração prevista sob '{prefix}' no manifesto do R2 (item 1).", file=sys.stderr)
    sys.exit(1)
for e in entries:
    print(e)
PYEOF
) || { log "ERRO CRÍTICO (item 1): falha ao ler as migrações do manifesto do R2. ABORTANDO."; exit 1; }

MIGRATIONS=()
while IFS= read -r rel; do
  [[ -z "$rel" ]] && continue
  MIGRATIONS+=("$(basename "$rel")")
done <<< "$MIGRATIONS_RELAIS"
[[ "${#MIGRATIONS[@]}" -gt 0 ]] || { log "ERRO CRÍTICO (item 1): lista de migrações vazia após leitura do manifesto. ABORTANDO."; exit 1; }
log "Migrações resolvidas do manifesto do R2 (item 1): ${MIGRATIONS[*]}"

# ITEM 3: confirmar a estrutura REAL das tabelas internas do PocketBase 0.40.6
# antes de qualquer consulta às colunas. PRAGMA table_info é a fonte — nada
# inventado. _migrations tem 'file' e 'applied' (NÃO tem 'version').
MIG_COLS=$(sqlite3 "file:$REAL_DB?mode=ro" "PRAGMA table_info(_migrations)" 2>/dev/null | awk -F'|' '{print $2}' | sort | tr '\n' ' ' || true)
log "Colunas reais de _migrations: ${MIG_COLS:-vazio}"
if [[ "${MIG_COLS:-}" != *"file"* || "${MIG_COLS:-}" != *"applied"* ]]; then
  log "ERRO CRÍTICO (item 3): estrutura inesperada de _migrations (colunas reais: ${MIG_COLS:-vazio})."
  log "ABORTANDO antes de qualquer mutação no banco."
  exit 1
fi

# Consulta defensiva: _migrations por 'file' (coluna real da 0.40.6 — a coluna
# "version" NÃO existe e não será usada).
MIG_APPLIED=0
for mig in "${MIGRATIONS[@]}"; do
  C=$(sqlite3 "file:$REAL_DB?mode=ro" "SELECT count(*) FROM _migrations WHERE file = '$mig'" 2>/dev/null || echo 0)
  MIG_APPLIED=$((MIG_APPLIED + C))
  if [[ "$C" -eq 1 ]]; then
    log "OK: migração $mig registrada em _migrations.file."
  else
    log "migração $mig NÃO registrada em _migrations (nada a reverter no banco para ela)."
  fi
done

if [[ "$MIG_APPLIED" -gt 0 ]]; then
  # Remover os ARQUIVOS de migração do diretório real (PocketBase não deve
  # reaplicar; a reversão dos dados vem do snapshot do banco).
  for mig in "${MIGRATIONS[@]}"; do
    if [[ -f "$REAL_MIGRATIONS/$mig" ]]; then
      rm -f "$REAL_MIGRATIONS/$mig"
      log "arquivo de migração removido: $mig"
    fi
  done
  # Reversão dos dados: usar o snapshot consistente do backup (feito via API
  # do SQLite — sem cp de banco ativo, sem WAL/SHM).
  DB_BACKUP=$(ls -1 "$BACKUP"/db-*/data.db 2>/dev/null | sort | tail -n1 || true)
  if [[ -z "$DB_BACKUP" || ! -f "$DB_BACKUP" ]]; then
    log "ERRO CRÍTICO (item 5): snapshot de banco não encontrado em $BACKUP/db-*/data.db — restauração de banco IMPOSSÍVEL."
    log "ABORTANDO O ROLLBACK (nada de continuar sem restaurar os bancos)."
    exit 1
  fi
  INTEGRITY=$(sqlite3 "file:$DB_BACKUP?mode=ro" "PRAGMA integrity_check" 2>/dev/null || echo "erro")
  if [[ "$INTEGRITY" != "ok" ]]; then
    log "ERRO CRÍTICO (item 5): snapshot do banco com integridade suspeita ($INTEGRITY) — restauração NÃO executada."
    log "ABORTANDO O ROLLBACK (nada de continuar sem restaurar os bancos)."
    exit 1
  fi
  # Restauração via API do SQLite: snapshot é autocontido (sem WAL/SHM).
  # Remove WAL/SHM residuais ANTES (quiescência já confirmada na etapa 1)
  # para que o snapshot não seja misturado com WAL antigo (item 8).
  rm -f "$REAL_DB-wal" "$REAL_DB-shm"
  if ! sqlite3 "$REAL_DB" ".restore '$DB_BACKUP'"; then
    log "ERRO CRÍTICO (item 5): falha no .restore do banco real a partir de $DB_BACKUP."
    log "ABORTANDO O ROLLBACK (nada de continuar sem restaurar os bancos)."
    exit 1
  fi
  log "OK: banco real restaurado a partir do snapshot consistente (via .restore, integrity_check=ok)."
  # ITEM 5: conferir a integridade do banco restaurado — falha é fatal.
  POS_INTEGRITY=$(sqlite3 "file:$REAL_DB?mode=ro" "PRAGMA integrity_check" 2>/dev/null || echo "erro")
  if [[ "$POS_INTEGRITY" != "ok" ]]; then
    log "ERRO CRÍTICO (item 5): banco real com integridade suspeita APÓS restauração ($POS_INTEGRITY)."
    log "ABORTANDO O ROLLBACK — intervenção manual necessária."
    exit 1
  fi
  log "OK: integridade do banco real confirmada após restauração."
else
  log "OK: nenhuma migração do manifesto registrada em _migrations — nada a reverter no banco."
fi

# ----------------------------------------------------------------------------
# 6. ITEM 5 — Chave pública anterior, mapa histórico ORIGINAL e confiança
#    histórica (item 6) no caminho EXATO declarado. Falha aqui é FATAL.
# ----------------------------------------------------------------------------
if [[ -f "$BACKUP/operator-anterior-$STAMP.pem" ]]; then
  install -m 0644 "$BACKUP/operator-anterior-$STAMP.pem" "$PUB_DEST"
  log "OK: chave pública anterior restaurada em $PUB_DEST."
else
  log "ERRO CRÍTICO (item 5): chave pública anterior não encontrada em $BACKUP/operator-anterior-$STAMP.pem."
  log "ABORTANDO O ROLLBACK — sem a chave anterior o ambiente não volta ao estado 0.3.7."
  exit 1
fi
if [[ -f "$BACKUP/confianca-historica-original-$STAMP.json" ]]; then
  install -m 0644 "$BACKUP/confianca-historica-original-$STAMP.json" "$RELEASE/confianca-historica-original.json"
  log "OK: mapa histórico ORIGINAL restaurado (não o mapa preparado)."
else
  log "ERRO CRÍTICO (item 5): mapa histórico ORIGINAL não encontrado em $BACKUP/confianca-historica-original-$STAMP.json."
  log "ABORTANDO O ROLLBACK."
  exit 1
fi

# ITEM 6 — restaurar a confiança histórica no caminho EXATO declarado
if [[ -f "$BACKUP/confianca-historica-$STAMP.json" ]]; then
  mkdir -p "$(dirname "$HISTORY_ACTIVE")"
  install -m 0644 "$BACKUP/confianca-historica-$STAMP.json" "$HISTORY_ACTIVE"
  log "OK (item 6): confiança histórica restaurada em $HISTORY_ACTIVE."
else
  log "ERRO CRÍTICO (item 6): confiança histórica não encontrada no backup ($BACKUP/confianca-historica-$STAMP.json)."
  log "ABORTANDO O ROLLBACK — a confiança histórica DEVE ser restaurada no caminho exato declarado."
  exit 1
fi

# ----------------------------------------------------------------------------
# 7. Reativar serviços e sockets. Falha em reativar = FATAL (item 5).
# ----------------------------------------------------------------------------
for svc in "${SERVICES[@]}"; do
  systemctl start "$svc" 2>/dev/null || true
done
for sock in "${SOCKETS[@]}"; do
  systemctl start "$sock" 2>/dev/null || true
done

sleep 3
for svc in "${SERVICES[@]}"; do
  if systemctl is-active --quiet "$svc"; then
    log "OK: $svc ativo."
  else
    log "ERRO CRÍTICO (item 5): $svc NÃO ativo após rollback — intervenção manual necessária."
    log "ABORTANDO com rc=1 (consulte journalctl -u $svc)."
    exit 1
  fi
done

# ----------------------------------------------------------------------------
# 8. Validação final
# ----------------------------------------------------------------------------
ESTADO_FINAL=$(sqlite3 "file:$REAL_CATALOG?mode=ro" "SELECT version FROM state WHERE id=1" 2>/dev/null || true)
log "Versão no catálogo real após rollback: ${ESTADO_FINAL:-desconhecida}"
if [[ "${ESTADO_FINAL:-}" == "0.3.7" ]]; then
  log "=== ROLLBACK CONCLUÍDO: ambiente restaurado ao estado 0.3.7. ==="
else
  log "=== ROLLBACK EXECUTADO — versão final no catálogo: ${ESTADO_FINAL:-desconhecida}. Confira manualmente. ==="
fi
exit 0
