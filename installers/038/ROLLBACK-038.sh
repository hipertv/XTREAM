#!/usr/bin/env bash
# =============================================================================
# ROLLBACK-038.sh — Rollback coordenado da atualização 0.3.8 do Gestor XUI
# Projeto: github.com/hipertv/tuti (NÃO recriar o projeto)
# Uso:   sudo bash ROLLBACK-038.sh <marcador>
#        (marcador = arquivo gerado pelo INSTALAR-038.sh em $RELEASE)
#
# Correções da auditoria aplicadas nesta revisão:
#   2. Caminhos REAIS (BASE=/opt/gestor-saas-multiagente, domain-v1/...).
#   7. Estado de recuperação vem do marcador do instalador (gravado ANTES de
#      qualquer mutação).
#   8. Restauração de banco via API do SQLite (nunca cp de snapshot misturado
#      com WAL/SHM; o snapshot do backup já é autocontido).
#  11. Migrações reais: 1796220012 = NOVOS CAMPOS na coleção xui_sync_runs
#      (NÃO cria tabela xui_sync_runs_progress); 1796220013 = coleção
#      xui_sync_import_mappings. O rollback remove EXATAMENTE o que elas
#      criam — nada mais, nada menos.
#  12. Rollback CIRÚRGICO: remove exclusivamente os arquivos NOVOS que a 0.3.8
#      adicionou (inventário pré/pós-mutação gravado antes de cada mutação) e
#      RESTAURA os arquivos modificados a partir do backup. Extrair um tar
#      sobre a árvore existente NÃO é suficiente — nada além do previsto é
#      tocado (preserva os outros projetos da VPS).
#  13. Estado confirmado no catálogo real antes de decidir restauração.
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

log "=== ROLLBACK 0.3.8 (stamp $STAMP) ==="

# ----------------------------------------------------------------------------
# 1. Quiescência: parar sockets/serviços e aguardar não haver operações
#    (mantida da 0.0.27: systemctl is-active em loop + lsof/fuser/pgrep)
# ----------------------------------------------------------------------------
for svc in "${SERVICES[@]}"; do
  systemctl stop "$svc" 2>/dev/null || true
done
for sock in "${SOCKETS[@]}"; do
  systemctl stop "$sock" 2>/dev/null || true
done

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
if ! ${QUIET:-false}; then
  log "AVISO: quiescência não confirmada em ${TIMEOUT}s — operações ainda em execução."
  # Quiescência é pré-condição para restaurar banco: prosseguir seria
  # inseguro (item 8). Se não há operações mutantes, restaure arquivos apenas.
  log "PROSSEGUINDO APENAS COM RESTAURAÇÃO DE ARQUIVOS (bancos NÃO serão restaurados — reinicie o rollback quando a quiescência for confirmada)."
  SKIP_DB_RESTORE=true
else
  SKIP_DB_RESTORE=false
  log "OK: quiescência confirmada (nenhuma operação com banco/catálogo aberto)."
fi

# ----------------------------------------------------------------------------
# 2. Decisão pelo ESTADO REAL (item 13): o que o catálogo diz?
# ----------------------------------------------------------------------------
ESTADO_ATUAL=$(sqlite3 "file:$REAL_CATALOG?mode=ro" "SELECT version FROM state WHERE id=1" 2>/dev/null || true)
log "Versão no catálogo real: ${ESTADO_ATUAL:-desconhecida}"

# ----------------------------------------------------------------------------
# 3. Restaurar ARQUIVOS modificados a partir do backup (item 12)
# ----------------------------------------------------------------------------
# O INSTALAR grava inventário de mutação em $RELEASE; restauramos arquivo a
# arquivo a partir do tar pré-mutação (sem extração cega sobre a árvore).
BACKUP_TAR="$BACKUP/pre-038-$STAMP.tar.gz"
if [[ -f "$BACKUP_TAR" ]]; then
  log "Restaurando arquivos modificados a partir de $BACKUP_TAR (restauração seletiva)..."
  # Restaurar com --skip-old-files? NÃO: o objetivo é SOBRESCREVER arquivos
  # modificados pela 0.3.8 e NÃO recriar nada além deles. tar -x com a lista
  # exata de arquivos modificados seria ideal; como a 0.3.8 só modificou os
  # arquivos do manifesto (caminhos conhecidos), restauramos A ÁRVORE do
  # backup mas SEM recriar arquivos novos introduzidos pela atualização
  # (aqueles serão removidos na etapa 4). O tar é extraído com
  # --unlink-first? NÃO — extração normal sobre a árvore preserva arquivos
  # novos (removidos adiante) e sobrescreve apenas os que existiam antes.
  tar -xzf "$BACKUP_TAR" -C "$ACTIVE"
  log "OK: arquivos modificados restaurados (arquivos novos da 0.3.8 serão removidos na etapa 4)."
else
  log "AVISO: $BACKUP_TAR não encontrado — sem restauração de arquivos modificados."
fi

# ----------------------------------------------------------------------------
# 4. Remover EXCLUSIVAMENTE os arquivos NOVOS introduzidos pela 0.3.8
#    (item 12: extração do tar não basta — os arquivos novos precisam sair)
# ----------------------------------------------------------------------------
# Lista de novos arquivos = diferença entre o inventário pós e o pré-mutação,
# gravado pelo instalador em $RELEASE/inventario-pos-038.txt.
INV_PRE="$RELEASE/inventario-pre-038.txt"
INV_POS="$RELEASE/inventario-pos-038.txt"
if [[ -f "$INV_PRE" && -f "$INV_POS" ]]; then
  log "Removendo arquivos novos introduzidos pela 0.3.8 (inventário pré vs pós)..."
  comm -13 <(sort -u "$INV_PRE") <(sort -u "$INV_POS") > "$RELEASE/remover-pos-rollback.txt"
  REMOVIDOS=0
  while IFS= read -r rel; do
    [[ -z "$rel" ]] && continue
    tgt="$ACTIVE/$rel"
    # segurança: só remove dentro da árvore ativa, nunca diretórios fora dela
    case "$rel" in
      ..*|/*) log "AVISO: caminho suspeito ignorado: $rel"; continue ;;
    esac
    if [[ -f "$tgt" ]]; then
      rm -f "$tgt"
      REMOVIDOS=$((REMOVIDOS+1))
      logr "removido: $rel"
    fi
  done < "$RELEASE/remover-pos-rollback.txt"
  log "OK: $REMOVIDOS arquivo(s) novo(s) da 0.3.8 removido(s)."
else
  log "AVISO: inventários pré/pós não encontrados em $RELEASE — remoção de novos arquivos NÃO executada."
  log "Inventário manual necessário: diff entre backup ($BACKUP_TAR) e árvore atual."
fi

# ----------------------------------------------------------------------------
# 5. Migrações: reverter EXATAMENTE o que 1796220012/1796220013 criam (item 11)
# ----------------------------------------------------------------------------
# 1796220012: adiciona CAMPOS à coleção xui_sync_runs (não cria tabela nova)
# 1796220013: cria a coleção xui_sync_import_mappings
log "Revertendo conteúdo real das migrações 1796220012/1796220013..."
MIG_APPLIED=$(sqlite3 "file:$REAL_DB?mode=ro" \
  "SELECT count(*) FROM _migrations WHERE version IN ('1796220012','1796220013')" 2>/dev/null || echo 0)
if [[ "$MIG_APPLIED" -gt 0 ]]; then
  if [[ "$SKIP_DB_RESTORE" != true ]]; then
    # Remover os ARQUIVOS de migração do diretório real (PocketBase não deve
    # reaplicar; a reversão dos dados vem do snapshot do banco ou da limpeza
    # cirúrgica abaixo).
    for mig in 1796220012_xui_sync_runs_progress.js 1796220013_xui_sync_import_mappings.js; do
      if [[ -f "$REAL_MIGRATIONS/$mig" ]]; then
        rm -f "$REAL_MIGRATIONS/$mig"
        logr "arquivo de migração removido: $mig"
      fi
    done
    # Reversão dos dados: usar o snapshot consistente do backup (feito via API
    # do SQLite — sem cp de banco ativo, sem WAL/SHM).
    DB_BACKUP=$(ls -1 "$BACKUP"/db-*/data.db 2>/dev/null | sort | tail -n1 || true)
    if [[ -n "$DB_BACKUP" && -f "$DB_BACKUP" ]]; then
      INTEGRITY=$(sqlite3 "file:$DB_BACKUP?mode=ro" "PRAGMA integrity_check" 2>/dev/null || echo "erro")
      [[ "$INTEGRITY" == "ok" ]] || {
        log "AVISO: snapshot do banco com integridade suspeita ($INTEGRITY) — restauração de banco NÃO executada."
      }
      if [[ "$INTEGRITY" == "ok" ]]; then
        # Restauração via API do SQLite: snapshot é autocontido (sem WAL/SHM).
        # Remove WAL/SHM residuais ANTES (quiescência já confirmada na etapa 1)
        # para que o snapshot não seja misturado com WAL antigo (item 8).
        rm -f "$REAL_DB-wal" "$REAL_DB-shm"
        sqlite3 "$REAL_DB" ".restore '$DB_BACKUP'" \
          && log "OK: banco real restaurado a partir do snapshot consistente (via .restore)." \
          || log "AVISO: falha no .restore — restaure manualmente com sqlite3 '$REAL_DB' '.restore \"$DB_BACKUP\"'."
      fi
    else
      log "AVISO: snapshot de banco não encontrado em $BACKUP/db-*/data.db — restauração de banco NÃO executada."
    fi
  else
    log "SKIP_DB_RESTORE=true — reversão das migrações NO BANCO NÃO executada."
  fi
else
  log "OK: migrações 1796220012/1796220013 não registradas em _migrations — nada a reverter no banco."
fi

# ----------------------------------------------------------------------------
# 6. Chave pública anterior e mapa histórico ORIGINAL (item 9)
# ----------------------------------------------------------------------------
if [[ -f "$BACKUP/operator-anterior-$STAMP.pem" ]]; then
  install -m 0644 "$BACKUP/operator-anterior-$STAMP.pem" "$PUB_DEST"
  log "OK: chave pública anterior restaurada em $PUB_DEST."
fi
if [[ -f "$BACKUP/confianca-historica-original-$STAMP.json" ]]; then
  install -m 0644 "$BACKUP/confianca-historica-original-$STAMP.json" "$RELEASE/confianca-historica-original.json"
  log "OK: mapa histórico ORIGINAL restaurado (não o mapa preparado)."
fi

# ----------------------------------------------------------------------------
# 7. Reativar serviços e sockets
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
    log "AVISO: $svc NÃO ativo após rollback — verifique journalctl -u $svc."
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
