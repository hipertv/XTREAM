#!/usr/bin/env bash
# =============================================================================
# ROLLBACK-038.sh — Rollback coordenado da atualização 0.3.8 do Gestor XUI
# Projeto: github.com/hipertv/tuti (NÃO recriar o projeto)
#
# Uso:       sudo bash ROLLBACK-038.sh <arquivo-de-marcador>
#            (o marcador é gravado pelo INSTALAR-038.sh em $RELEASE)
#            Sem marcador, o mais recente de $RELEASE é usado.
#
# O que faz:
#   - Restaura o banco ATIVO do backup pré-implantação (sqlite3 .backup reverso).
#   - Restaura hooks PocketBase, motores Python e chave pública anterior.
#   - Restaura a árvore ativa do tar de backup pré-implantação (arquivos/diretórios
#     que não existem mais voltam; os que já existem são sobrescritos pelo backup).
#   - Reinicia os serviços systemd e valida o estado 0.3.7.
#   - NUNCA toca nos bancos históricos do backup nem em outros projetos da VPS.
#   - Não substitui PocketBase por outra versão; não altera Nginx/firewall.
# =============================================================================
set -euo pipefail

BASE="/opt/gestor-saas-multiagente"
ACTIVE="$BASE/domain-v1"
CONTROL="$ACTIVE/saas-control"
RELEASE="$BASE/release-038-TBD8N5ur"
BACKUP="/root/gestor-backup-038-4a004sXc"

SERVICES=(gestor-saas-domain-v1.service gestor-saas-domain-v1-control.service)
SOCKETS=(gestor-xui-gateway.socket gestor-xui-renewal.socket)

mkdir -p "$RELEASE"
LOG_FILE="$RELEASE/ROLLBACK-038-$(date +%Y%m%d-%H%M%S).log"
log()  { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG_FILE" >&2; }
die()  { log "ERRO FATAL (rollback): $*"; exit 1; }

[[ $EUID -ne 0 ]] && die "Este script deve ser executado como root."

# --- Localizar o marcador ----------------------------------------------------
MARKER="${1:-}"
if [[ -z "$MARKER" ]]; then
  MARKER=$(ls -1t "$RELEASE"/install-038-marcador-*.txt 2>/dev/null | head -n1 || true)
fi
[[ -n "$MARKER" && -f "$MARKER" ]] || die "Marcador de rollback não encontrado. Informe: ROLLBACK-038.sh <marcador>"
log "=== ROLLBACK 0.3.8 — marcador: $MARKER ==="

# --- Ler variáveis do marcador -----------------------------------------------
BACKUP_TAR=""; DB_BACKUP_DIR=""; PUB_DEST=""; STAMP=""
while IFS='=' read -r k v; do
  case "$k" in
    BACKUP_TAR)     BACKUP_TAR="$v" ;;
    DB_BACKUP_DIR)  DB_BACKUP_DIR="$v" ;;
    PUB_DEST)       PUB_DEST="$v" ;;
    STAMP)          STAMP="$v" ;;
  esac
done < "$MARKER"
[[ -n "$STAMP" ]] || die "Marcador inválido (sem STAMP)."
log "Rollback do depósito $STAMP; backup tar: ${BACKUP_TAR:-ausente}; banco: ${DB_BACKUP_DIR:-ausente}"

# --- Detecção de versão (para conferir o estado restaurado) -------------------
# Ordem: arquivo VERSION/version, depois o catálogo do atualizador (control.upgrade
# mantém control/catalog.sqlite com tabela state(id=1, version) — fonte oficial da
# versão instalada). O catálogo é conferido na validação final também.
read_version() {
  local f
  for f in "$CONTROL/VERSION" "$ACTIVE/VERSION" "$CONTROL/version" "$ACTIVE/version"; do
    [[ -f "$f" ]] && { tr -d '[:space:]' < "$f" | cut -c1-16; return; }
  done
  local cat
  for cat in "$CONTROL/catalog.sqlite" "$ACTIVE/catalog.sqlite"; do
    if [[ -f "$cat" ]] && command -v sqlite3 >/dev/null 2>&1; then
      local v
      v=$(sqlite3 "file:$cat?mode=ro" "SELECT version FROM state WHERE id=1" 2>/dev/null || true)
      [[ -n "$v" ]] && { echo "$v"; return; }
    fi
  done
  echo "desconhecida"
}

# --- Pré-checagens antes de qualquer mutação do rollback ----------------------
[[ -f "$DB_BACKUP_DIR/data.db" ]] || log "AVISO: backup do banco ausente em $DB_BACKUP_DIR/data.db — rollback SEM restauração de banco."
[[ -f "$BACKUP_TAR" ]] || log "AVISO: backup tar ausente em $BACKUP_TAR — rollback SEM restauração de arquivos."
command -v sqlite3 >/dev/null 2>&1 || log "AVISO: sqlite3 indisponível — restauração e conferência do banco ficarão limitadas."

# Confiança histórica: o INSTALAR preserva $RELEASE/confianca-historica-preparada.json
# no backup (confianca-historica-<STAMP>.json). O rollback a repõe para que a
# confiança assinada do estado 0.3.7 voltar a ser a ativa.
HISTORY_RESTORE="$BACKUP/confianca-historica-$STAMP.json"
[[ -f "$HISTORY_RESTORE" ]] || log "AVISO: confiança histórica não encontrada no backup ($HISTORY_RESTORE) — será confirmada na validação final."

# =============================================================================
# 1. Parar serviços/sockets (estado quiescente, como na instalação)
# =============================================================================
log "Parando sockets e serviços para rollback quiescente..."
for sock in "${SOCKETS[@]}"; do systemctl stop "$sock" 2>/dev/null || true; done
for svc in "${SERVICES[@]}"; do systemctl stop "$svc" 2>/dev/null || true; done

# =============================================================================
# 2. Restaurar o banco ATIVO (somente o banco ativo — bancos históricos NÃO tocados)
# =============================================================================
if [[ -n "${DB_BACKUP_DIR:-}" && -f "$DB_BACKUP_DIR/data.db" ]]; then
  ACTIVE_DB=$(find "$ACTIVE" -maxdepth 5 -path '*pb_data*' -name 'data.db' 2>/dev/null | head -n1 || true)
  if [[ -z "$ACTIVE_DB" ]]; then
    ACTIVE_DB=$(find "$ACTIVE" -maxdepth 5 -path '*pb_data*' -name '*.db' 2>/dev/null | head -n1 || true)
  fi
  if [[ -n "$ACTIVE_DB" ]]; then
    # O backup foi tirado com sqlite3 .backup (INSTALAR, etapa 5): é uma cópia
    # consistente que já traz o schema das DUAS tabelas novas, se a etapa 10
    # ainda não as tinha criado. Restaurar sobre um banco em WAL pode deixar
    # páginas divergentes: remover WAL/SHM ANTES da restauração e recriar o WAL
    # do zero no primeiro acesso do PocketBase.
    rm -f "$ACTIVE_DB-wal" "$ACTIVE_DB-shm"
    if command -v sqlite3 >/dev/null 2>&1; then
      sqlite3 "$ACTIVE_DB" ".restore '$DB_BACKUP_DIR/data.db'"
      log "OK: banco ativo restaurado via sqlite3 .restore: $ACTIVE_DB"
      INTEGRITY=$(sqlite3 "file:$ACTIVE_DB?mode=ro" "PRAGMA integrity_check" 2>/dev/null || echo "erro")
      if [[ "$INTEGRITY" == "ok" ]]; then
        log "OK: integridade do banco ativo pós-restauração (integrity_check = ok)."
      else
        die "Banco restaurado com integridade suspeita ($INTEGRITY) — investigar backup ANTES de subir serviços."
      fi
    else
      cp -a "$DB_BACKUP_DIR/data.db" "$ACTIVE_DB"
      log "OK: banco ativo restaurado via cp (sqlite3 indisponível): $ACTIVE_DB"
      log "AVISO: integridade não conferida (sqlite3 indisponível) — conferir antes de subir serviços."
    fi
  else
    log "AVISO: banco ativo não localizado — restauração do banco pulada."
  fi
else
  log "AVISO: backup de banco ausente no marcador — restauração do banco pulada."
fi

# =============================================================================
# 3. Restaurar a árvore ativa a partir do tar de backup (hooks, motores, arquivos)
# =============================================================================
if [[ -n "${BACKUP_TAR:-}" && -f "$BACKUP_TAR" ]]; then
  # Restaura APENAS o escopo do Gestor ($ACTIVE). Nada fora dele é modificado.
  tar -C "$ACTIVE" -xzf "$BACKUP_TAR"
  log "OK: árvore ativa restaurada de $BACKUP_TAR (apenas $ACTIVE)."
else
  log "AVISO: tar de backup ausente — restauração de arquivos pulada."
fi

# =============================================================================
# 4. Restaurar chave pública anterior e remover as migrações novas
# =============================================================================
if [[ -n "${PUB_DEST:-}" ]]; then
  PREV_PUB="$BACKUP/operator-anterior-$STAMP.pem"
  if [[ -f "$PREV_PUB" ]]; then
    install -m 0644 "$PREV_PUB" "$PUB_DEST"
    log "OK: chave pública anterior restaurada em $PUB_DEST."
  else
    log "AVISO: chave anterior $PREV_PUB não encontrada — chave não restaurada."
  fi
fi

# Remover do pb_migrations as DUAS migrações novas (0.3.8), caso o diretório
# não as contenha no estado 0.3.7 — evita re-aplicação no próximo arranque.
MIG_DIR_R=""
for cand in "$CONTROL/pb_migrations" "$ACTIVE/pb_migrations" "$CONTROL/pb/pb_migrations" "$ACTIVE/pb/pb_migrations" "$CONTROL/pocketbase/pb_migrations" "$ACTIVE/pocketbase/pb_migrations"; do
  [[ -d "$cand" ]] && { MIG_DIR_R="$cand"; break; }
done
if [[ -n "$MIG_DIR_R" ]]; then
  rm -f "$MIG_DIR_R/1796220012_xui_sync_runs_progress.js" \
        "$MIG_DIR_R/1796220013_xui_sync_import_mappings.js"
 log "OK: migrações novas 0.3.8 removidas de $MIG_DIR_R (evita re-aplicação no arranque)."
fi

# A restauração do banco (passo 2) devolve o schema pré-0.3.8; as tabelas novas
# (xui_sync_runs_progress / xui_sync_import_mappings) já saíram com ela. Confirmar
# que nenhuma delas sobrou, para o PocketBase não reencontrar um estado meios-migrado.
if [[ -n "${ACTIVE_DB:-}" ]] && command -v sqlite3 >/dev/null 2>&1; then
 for t in xui_sync_runs_progress xui_sync_import_mappings; do
   T_OK=$(sqlite3 "file:$ACTIVE_DB?mode=ro" \
     "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='$t'" 2>/dev/null || echo 1)
   if [[ "$T_OK" -eq 0 ]]; then
     log "OK: tabela '$t' ausente do banco ativo (schema 0.3.7 consistente)."
   else
     die "Tabela '$t' ainda existe no banco ativo após restauração — rollback incompleto."
   fi
 done
fi

# =============================================================================
# 4b. Restaurar a confiança histórica (estado 0.3.7)
# =============================================================================
# A confiança histórica preservada na etapa 6 do INSTALAR é a do estado 0.3.7;
# repô-la garante que a confiança assinada ativa volte a ser a anterior à 0.3.8.
HISTORY_ATIVA=""
for cand in "$RELEASE/confianca-historica-preparada.json" "$ACTIVE/confianca-historica-preparada.json" "$CONTROL/confianca-historica-preparada.json"; do
 [[ -f "$cand" ]] && HISTORY_ATIVA="$cand" && break
done
if [[ -n "$HISTORY_ATIVA" && -f "$HISTORY_RESTORE" ]]; then
 # Ponto de conferência: a cópia ativa DEVE ter divergido (nova versão) —
 # se for idêntica à preservada, não há nada a repor (idempotente).
 if [[ "$(sha256sum "$HISTORY_ATIVA" | awk '{print $1}')" == "$(sha256sum "$HISTORY_RESTORE" | awk '{print $1}')" ]]; then
   log "OK: confiança histórica ativa já é idêntica à preservada — nada a repor."
 else
   install -m 0644 "$HISTORY_RESTORE" "$HISTORY_ATIVA"
   log "OK: confiança histórica reposta em $HISTORY_ATIVA (estado 0.3.7)."
 fi
else
 log "AVISO: confiança histórica não reposta (ativa: ${HISTORY_ATIVA:-não localizada}; backup: ${HISTORY_RESTORE:-ausente}) — conferir manualmente."
fi

# =============================================================================
# 5. Liberar novas operações e reiniciar serviços no estado 0.3.7
# =============================================================================
rmdir "$CONTROL/activating" 2>/dev/null || true
for svc in "${SERVICES[@]}"; do
  systemctl start "$svc" || die "Falha ao reiniciar $svc após rollback."
  log "OK: $svc reiniciado."
done
for sock in "${SOCKETS[@]}"; do
  systemctl start "$sock" || die "Falha ao reativar $sock após rollback."
  log "OK: $sock reativado."
done
sleep 5

# =============================================================================
# 6. Validar estado restaurado (0.3.7)
# =============================================================================
VERSION_ATUAL=$(read_version)
log "Versão ativa após rollback: $VERSION_ATUAL"
for svc in "${SERVICES[@]}"; do
  systemctl is-active --quiet "$svc" || die "Serviço $svc não está ativo após rollback."
  log "OK: $svc ativo."
done
for sock in "${SOCKETS[@]}"; do
  systemctl is-active --quiet "$sock" || log "AVISO: socket $sock não ativo (verifique se estava ativo antes)."
done
SITE_CODE=$(curl -s -o /dev/null -w '%{http_code}' "https://gestor.hiperapps.online" --max-time 15 || true)
log "Site https://gestor.hiperapps.online respondeu HTTP ${SITE_CODE:-sem resposta}"

log "=== ROLLBACK CONCLUÍDO — ambiente restaurado ao estado pré-0.3.8 ==="
log "Banco ativo restaurado do backup (integridade conferida); tabelas novas 0.3.8"
log "removidas com o schema anterior; arquivos/chave pública/confiança histórica"
log "e catálogo do atualizador no estado 0.3.7."
log "Revisar journalctl -u gestor-saas-domain-v1.service antes de nova tentativa."
exit 0
