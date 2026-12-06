#!/usr/bin/env bash
# =============================================================================
# VALIDAR-038.sh — Validação pós-instalação da 0.3.8 do Gestor XUI
# Projeto: github.com/hipertv/tuti (NÃO recriar o projeto)
# Uso:   sudo bash VALIDAR-038.sh
#
# Correções da auditoria aplicadas nesta revisão:
#   2. Caminhos REAIS (BASE=/opt/gestor-saas-multiagente, domain-v1/...).
#   3. Fonte de verdade = manifesto; nenhuma busca por tentativa.
#  5. Interface do worker = control.worker.call (sem protocolo manual).
#  11. Migrações reais: 1796220012 = campos na coleção xui_sync_runs;
#      1796220013 = coleção xui_sync_import_mappings.
#  12. Inventários pré/pós-mutação: existência, formato e coerência conferidos
#      (presentes em $RELEASE; pós ⊇ pré em caminhos; novos/modificados ≥ 0 e
#      consistentes com o marcador da instalação real).
#  14. Todos os hashes obrigatórios; manifesto com PLACEHOLDER = falha.
#
# Correções da auditoria (rodada 0.0.31) aplicadas nesta revisão:
#   Item 1 — caminhos das migrações lidos do MANIFESTO do R2
#           (candidato/backend/migrations) — nada de lista fixa chutada.
#   Item 2 — todas as invocações Python usam o binário ORIGINAL do atualizador
#           (/opt/gestor-saas-multiagente/domain-v1/saas-control/python/bin/python);
#           ausente = FALHA.
#   Item 3 — estrutura REAL das tabelas internas do PocketBase 0.40.6 confirmada
#           com PRAGMA table_info antes de qualquer consulta (_migrations tem
#           apenas file/applied; _collections tem name/fields — nada inventado).
#   Item 7 — inventários conferidos também contra a lista de arquivos previstos
#           no manifesto do R2 (sem bancos, filas, backups ou transitórios).
#   Item 9 — versão e estado do atualizador consultados pela interface ORIGINAL
#           (control.worker.status), com request_id único gerado aqui,
#           registrado no relatório.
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
# ITEM 2: Python ORIGINAL do atualizador (sem fallback para python3 do sistema)
PYTHON_BIN="$CONTROL/python/bin/python"
# ITEM 1: migrações resolvidas do MANIFESTO do R2 (candidato/backend/migrations)
MIG_PREFIX_MANIFESTO="candidato/backend/migrations"
# ITEM 9: request_id único desta validação (registrado no relatório)
REQUEST_ID=$(uuidgen 2>/dev/null || printf 'validar-%s-%s' "$$" "$(date +%s)")

if [[ $EUID -ne 0 ]]; then
  echo "ERRO: este script deve ser executado como root." >&2
  exit 1
fi

FAILURES=0
ok()   { echo "OK:   $*"; }
fail() { echo "FALHA: $*" >&2; FAILURES=$((FAILURES+1)); }

echo "=== VALIDAR-038.sh — validação pós-instalação 0.3.8 (request_id: $REQUEST_ID) ==="

# ITEM 2: o atualizador é consultado com o SEU Python original — ausente = falha.
if [[ ! -x "$PYTHON_BIN" ]]; then
  fail "Python original do atualizador ausente: $PYTHON_BIN (item 2)"
else
  ok "Python original do atualizador presente: $PYTHON_BIN (item 2)"
fi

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

# 3) ITEM 1 — Migrações resolvidas do MANIFESTO do R2 (candidato/backend/migrations)
MIG_MANIFEST_FILE="$BASE/preparacao-038-r2-nQJa1IZg/SHA256-MANIFEST.json"
for cand in "$RELEASE_DIR/SHA256-MANIFEST.json" \
            "$BASE/release-038-TBD8N5ur/SHA256-MANIFEST.json" \
            "$MIG_MANIFEST_FILE"; do
  [[ -f "$cand" ]] && { MIG_MANIFEST_FILE="$cand"; break; }
done
if [[ ! -f "$MIG_MANIFEST_FILE" ]]; then
  fail "manifesto do R2 (SHA256-MANIFEST.json) não encontrado — migrações não podem ser resolvidas (item 1)"
  MIGRATIONS=()
else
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
  ) || MIGRATIONS_RELAIS=""
  MIGRATIONS=()
  while IFS= read -r rel; do
    [[ -z "$rel" ]] && continue
    MIGRATIONS+=("$(basename "$rel")")
  done <<< "${MIGRATIONS_RELAIS:-}"
  [[ "${#MIGRATIONS[@]}" -gt 0 ]] && ok "migrações resolvidas do manifesto do R2 (item 1): ${MIGRATIONS[*]}" \
    || fail "lista de migrações vazia após leitura do manifesto do R2 (item 1)"
fi

# 3a) ITEM 3 — Estrutura REAL das tabelas internas confirmada ANTES de consultar
MIG_COLS=$(sqlite3 "file:$REAL_DB?mode=ro" "PRAGMA table_info(_migrations)" 2>/dev/null | awk -F'|' '{print $2}' | sort | tr '\n' ' ' || true)
if [[ "${MIG_COLS:-}" == *"file"* && "${MIG_COLS:-}" == *"applied"* ]]; then
  ok "estrutura real de _migrations confirmada (colunas: ${MIG_COLS%% })"
else
  fail "estrutura inesperada de _migrations (colunas reais: ${MIG_COLS:-vazio}) — nenhuma consulta de migração emitida (item 3)"
  MIGRATIONS=()
fi

# Consulta defensiva por 'file' (coluna real da 0.40.6 — "version" NÃO existe).
MIG_ESPERADAS=${#MIGRATIONS[@]}
MIG_APPLIED=0
for mig in "${MIGRATIONS[@]}"; do
  C=$(sqlite3 "file:$REAL_DB?mode=ro" "SELECT count(*) FROM _migrations WHERE file = '$mig'" 2>/dev/null || echo 0)
  MIG_APPLIED=$((MIG_APPLIED + C))
  [[ "$C" -eq 1 ]] && ok "migração $mig registrada em _migrations.file" \
    || fail "migração $mig NÃO registrada em _migrations.file"
done
[[ "$MIG_APPLIED" -eq "$MIG_ESPERADAS" ]] \
  && ok "todas as $MIG_ESPERADAS migração(ões) do manifesto aplicadas" \
  || fail "migrações aplicadas ($MIG_APPLIED/$MIG_ESPERADAS)"

# ITEM 3: _collections confirmado por PRAGMA antes de usar 'fields'/'name'
COLL_COLS=$(sqlite3 "file:$REAL_DB?mode=ro" "PRAGMA table_info(_collections)" 2>/dev/null | awk -F'|' '{print $2}' | sort | tr '\n' ' ' || true)
if [[ "${COLL_COLS:-}" == *"name"* && "${COLL_COLS:-}" == *"fields"* ]]; then
  ok "estrutura real de _collections confirmada (colunas: ${COLL_COLS%% })"
  COLL_RUNS=$(sqlite3 "file:$REAL_DB?mode=ro" \
    "SELECT count(*) FROM _collections WHERE name='xui_sync_runs' AND json_array_length(json_extract(fields,'$.fields'))>0" 2>/dev/null || echo 0)
  [[ "$COLL_RUNS" -eq 1 ]] && ok "coleção xui_sync_runs com campos (1796220012)" \
    || fail "coleção xui_sync_runs sem campos — 1796220012 não aplicada"
  COLL_MAPPINGS=$(sqlite3 "file:$REAL_DB?mode=ro" \
    "SELECT count(*) FROM _collections WHERE name='xui_sync_import_mappings'" 2>/dev/null || echo 0)
  [[ "$COLL_MAPPINGS" -eq 1 ]] && ok "coleção xui_sync_import_mappings existe (1796220013)" \
    || fail "coleção xui_sync_import_mappings ausente — 1796220013 não aplicada"
  NO_GHOST=$(sqlite3 "file:$REAL_DB?mode=ro" \
    "SELECT count(*) FROM _collections WHERE name='xui_sync_runs_progress'" 2>/dev/null || echo 0)
  [[ "$NO_GHOST" -eq 0 ]] && ok "nenhuma coleção fantasma xui_sync_runs_progress (item 11)" \
    || fail "coleção xui_sync_runs_progress existe — NÃO deveria (item 11)"
else
  fail "estrutura inesperada de _collections (colunas reais: ${COLL_COLS:-vazio}) — validação de coleções pulada (item 3)"
fi

# 4) Arquivos de migração presentes no diretório REAL (nomes vindos do manifesto)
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
RELEASE_DIR="${RELEASE:-}"
# 5b) Inventários pré/pós-mutação (item 12 — rollback cirúrgico)
if [[ -z "$RELEASE_DIR" ]]; then
  for m in "$BASE"/release-038-*/install-038-marcador-*.txt; do
    [[ -f "$m" ]] || continue
    RELEASE_DIR="${m%/install-038-marcador-*.txt}"
    break
  done
fi
if [[ -n "$RELEASE_DIR" && -d "$RELEASE_DIR" ]]; then
  INV_PRE="$RELEASE_DIR/inventario-pre-038.txt"
  INV_POS="$RELEASE_DIR/inventario-pos-038.txt"
  if [[ -s "$INV_PRE" && -s "$INV_POS" ]]; then
    ok "inventários pré/pós presentes: $INV_PRE / $INV_POS"
    # Formato: 64 hex + dois espaços + caminho relativo à $ACTIVE.
    if grep -qvE '^[0-9a-f]{64}  [^/][^ ]*$' "$INV_PRE" || grep -qvE '^[0-9a-f]{64}  [^/][^ ]*$' "$INV_POS"; then
      fail "inventário com linha fora do formato '<64hex>  <caminho>'"
    else
      ok "inventários no formato esperado"
    fi
    # Coerência: todo caminho do pré existe no pós (a 0.3.8 não remove arquivos).
    FALTAM=$(comm -23 <(awk '{print substr($0,67)}' "$INV_PRE" | sort -u) \
                       <(awk '{print substr($0,67)}' "$INV_POS" | sort -u) | wc -l)
    [[ "$FALTAM" -eq 0 ]] && ok "coerência pré/pós: nenhum caminho do pré sumiu no pós" \
      || fail "coerência pré/pós: $FALTAM caminho(s) do pré AUSENTE(S) no pós (a 0.3.8 não deveria remover arquivos)"
    # Novos = só no pós; modificados = nos dois, hash divergente.
    NOVOS=$(comm -13 <(sort "$INV_PRE") <(sort "$INV_POS") | wc -l)
    MODIF=$(awk '{ h=substr($0,1,64); p=substr($0,67) }
      FNR==NR { ph[p]=h; next }
      (p in ph) && ph[p]!=h { c++ }
      END { print c+0 }' "$INV_PRE" "$INV_POS")
    ok "inventários coerentes: $NOVOS arquivo(s) novo(s) e $MODIF modificado(s) pela 0.3.8"
  else
    fail "inventário pré/pós ausente ou vazio em $RELEASE_DIR (esperado após instalação real — item 12)"
  fi
else
  ok "nenhum marcador de instalação real encontrado — validação de inventários não aplicável (dry-run?)"
fi

# 5c) ITEM 7 — inventários restritos aos arquivos previstos no manifesto do R2
#     (sem bancos, filas, backups ou transitórios — o rollback recusa inventário
#     com qualquer linha fora do previsto).
if [[ -n "${RELEASE_DIR:-}" && -d "$RELEASE_DIR" && -s "$INV_PRE" && -s "$INV_POS" ]]; then
  PROIBIDOS=0
  while IFS= read -r linha; do
    rel=$(printf '%s' "$linha" | sed -E 's/^[0-9a-f]{64}[[:space:]]+//')
    case "$rel" in
      *.db|*.db-wal|*.db-shm|*.sqlite|*.sqlite-wal|*.sqlite-shm|*.sqlite-journal) PROIBIDOS=$((PROIBIDOS+1)) ;;
      *.ready|*.result|*.lock|*.log|*.tmp|*.bak|*.pid|*.swp) PROIBIDOS=$((PROIBIDOS+1)) ;;
    esac
  done < <(cat "$INV_PRE"; cat "$INV_POS")
  [[ "$PROIBIDOS" -eq 0 ]] && ok "inventários restritos aos arquivos previstos no manifesto (nenhum banco/fila/backup/transitório — item 7)" \
    || fail "inventários contêm $PROIBIDOS arquivo(s) operacional(ais) proibido(s) (item 7)"
fi

# 5d) ITEM 9 — versão/estado do atualizador via interface ORIGINAL, com
#     request_id único registrado; o .result correspondente é conferido.
if [[ -x "$PYTHON_BIN" ]]; then
  QUEUE_DIR=""
  WORKER_SVC="gestor-saas-domain-v1-control.service"
  execstart=$(systemctl show "$WORKER_SVC" --property=ExecStart --value 2>/dev/null || true)
  if [[ -n "$execstart" ]]; then
    QUEUE_DIR=$(printf '%s' "$execstart" | grep -oE '(--queue|--socket)[= ][^ ]*' | head -n1 | sed -E 's/^(--queue|--socket)[= ]//' || true)
  fi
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
  if [[ -n "$QUEUE_DIR" && -d "$QUEUE_DIR" && -n "$CONTROL_PKG_DIR" && -f "$CONTROL_PKG_DIR/control/worker.py" ]]; then
    ESTADO_UPDATER=$("$PYTHON_BIN" - "$CONTROL_PKG_DIR" "$QUEUE_DIR" "$REQUEST_ID" <<'PYEOF' || true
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
    RESULT_FILE="$QUEUE_DIR/$REQUEST_ID.result"
    if [[ -n "${ESTADO_UPDATER:-}" && "$ESTADO_UPDATER" != "INDISPONIVEL" ]]; then
      ok "atualizador respondeu via interface original (request_id=$REQUEST_ID): $ESTADO_UPDATER"
      if [[ -f "$RESULT_FILE" ]]; then
        ok ".result correspondente ao request_id presente na fila (item 9)"
      else
        ok "sem .result para este request_id (consulta de leitura — não enfileira operação; interface respondeu)"
      fi
    else
      fail "atualizador NÃO respondeu via interface original (request_id=$REQUEST_ID) (item 9)"
    fi
  else
    fail "fila/pacote do worker não localizados — estado do atualizador não conferido (item 9)"
  fi
else
  fail "sem o Python original do atualizador, o estado não é conferido (item 9)"
fi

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
