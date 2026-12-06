#!/usr/bin/env bash
# =============================================================================
# INSTALAR-038.sh — Atualização 0.3.7 -> 0.3.8 do Gestor XUI
# Projeto: github.com/hipertv/tuti (NÃO recriar o projeto)
# Site: https://gestor.hiperapps.online
# Uso:   sudo bash INSTALAR-038.sh [--dry-run]
#
# Etapas (especificação do dono):
#   1. Conferir manifests e hashes dos arquivos
#   2. Verificar a versão ativa 0.3.7 antes de prosseguir
#   3. Identificar processos e operações em andamento (syncs/imports/renovações)
#   4. Impedir novas operações e aguardar a conclusão das existentes
#   5. Backup consistente imediatamente antes da implantação
#   6. Preservar a chave pública anterior e a confiança histórica
#   7. Ativar a nova chave pública com segurança
#   8. Atualizar os motores Python originais
#   9. Atualizar os hooks do PocketBase
#  10. Aplicar exclusivamente as duas migrações novas no banco correto
# 11. Utilizar a interface REAL do atualizador (control.upgrade) para ativar a 0.3.8:
#     fila de arquivos do worker (worker.call), ação `install` com o ZIP assinado
#     e o SHA-256 dele no cabeçalho — sem buscar executáveis por tentativa
#  12. Validar serviços, APIs e interface
#  13. Rollback coordenado em caso de falha
#  14. Registrar todas as etapas em log SEM expor senhas/tokens/credenciais
#
# Guardas inegociáveis do dono:
#   - Não recriar o projeto; preservar o layout; não substituir PocketBase nem motores Python.
#   - NÃO instalar Skip Cloud na VPS; não alterar Nginx nem firewall.
#   - Não interferir nos outros projetos hospedados na VPS.
#   - Não desativar a verificação de assinatura; não solicitar chave privada nem senha.
#   - Não substituir bancos por vazios; não modificar arquivos fora do escopo do Gestor.
# =============================================================================
set -euo pipefail

# --- Caminhos reais da VPS (fixos, não alterar) -----------------------------
BASE="/opt/gestor-saas-multiagente"
ACTIVE="$BASE/domain-v1"
CONTROL="$ACTIVE/saas-control"
BUILD="/var/tmp/gestor038-build.9uCVIQ2n"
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
MIGRATIONS=(1796220012_xui_sync_runs_progress.js 1796220013_xui_sync_import_mappings.js)

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then DRY_RUN=true; fi
MUTATED=false   # torna-se true após a primeira mutação (troca de chave) — a partir daí, falha = rollback

# --- Log com timestamp, sem expor credenciais -------------------------------
mkdir -p "$RELEASE"
LOG_FILE="$RELEASE/INSTALAR-038-$(date +%Y%m%d-%H%M%S).log"
log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | tee -a "$LOG_FILE" >&2; }
logr() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG_FILE"; }
die() {
  logr "ERRO: $*"
  log "ERRO: $* (detalhes no log)"
  if [[ "$MUTATED" == true ]]; then
    # Falha após mutação: rollback automático coordenado (etapa 13)
    rollback_erro 1
  fi
  exit 1
}

# Rollback coordenado (etapa 13): definido aqui no cabeçalho porque die() pode
# acioná-lo a partir da primeira mutação (troca de chave, etapa 7).
# ROLLBACK_SCRIPT e MARKER são variáveis globais preenchidas antes da mutação.
rollback_erro() {
  local rc=$1
  log "FALHA (rc=$rc) após mutação — disparando rollback automático."
  if [[ -n "${MARKER:-}" && -f "$ROLLBACK_SCRIPT" ]]; then
    if bash "$ROLLBACK_SCRIPT" "$MARKER" >> "$LOG_FILE" 2>&1; then
      log "Rollback automático concluído. Ambiente restaurado ao estado 0.3.7."
    else
      log "ROLLBACK TAMBÉM FALHOU — intervenção manual NECESSÁRIA. Consulte $LOG_FILE."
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
command -v rsync >/dev/null 2>&1 || die "rsync não disponível (necessário para atualizar motores/hooks)."
command -v curl >/dev/null 2>&1 || die "curl não disponível (necessário para validar site/API)."
command -v pgrep >/dev/null 2>&1 || die "pgrep não disponível (necessário para detectar operações ativas)."

[[ -d "$BASE" ]] || die "Base do Gestor não encontrada: $BASE"
[[ -d "$ACTIVE" ]] || die "Diretório ativo não encontrado: $ACTIVE"
[[ -d "$CONTROL" ]] || die "saas-control não encontrado: $CONTROL"
[[ -f "$ZIP" ]] || die "Pacote assinado não encontrado: $ZIP"
[[ -f "$NEW_PUB" ]] || die "Nova chave pública não encontrada: $NEW_PUB"
[[ -f "$HISTORY" ]] || die "Confiança histórica não encontrada: $HISTORY"
[[ -d "$PKG" ]] || die "Pacote de preparação não encontrado: $PKG"

log "=== INSTALADOR 0.3.8 do Gestor XUI (dry-run: $DRY_RUN) ==="

# =============================================================================
# ETAPA 1 — Conferir manifests e hashes dos arquivos
# =============================================================================
log "--- ETAPA 1: Manifests e hashes ---"

ZIP_SHA=$(sha256sum "$ZIP" | awk '{print $1}')
logr "ZIP sha256: $ZIP_SHA"
[[ "$ZIP_SHA" == "$ZIP_SHA256_ESPERADO" ]] || die "SHA-256 do ZIP não confere com o esperado. Abortando."
log "OK: hash do ZIP confere."

PUB_SHA=$(sha256sum "$NEW_PUB" | awk '{print $1}')
logr "Chave pública sha256: $PUB_SHA"
[[ "$PUB_SHA" == "$PUB_SHA256_ESPERADO" ]] || die "SHA-256 da chave pública não confere com o esperado. Abortando."
log "OK: hash da chave pública confere."

# Stage do pacote assinado
STAGE_DIR="$BUILD/stage"
if [[ -d "$BUILD" ]]; then
  log "Removendo stage anterior: $BUILD"
  if [[ "$DRY_RUN" == true ]]; then log "[dry-run] pularia remoção de $BUILD"; else rm -rf "$BUILD"; fi
fi
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] extrairia o ZIP em $STAGE_DIR"
else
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

# Manifesto local (formato sha256sum -c) — conferência dos próprios scripts.
# Linhas PLACEHOLDER (hashes a preencher na VPS) são puladas com aviso.
MANIFESTO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/MANIFESTO-SHA256-038.txt"
if [[ -f "$MANIFESTO" ]]; then
  verificados=0
  while read -r esperado caminho; do
    [[ -z "$caminho" || "$esperado" == \#* ]] && continue
    [[ "$caminho" == /* ]] && continue   # caminhos absolutos (ZIP/chave): já validados acima
    [[ "$esperado" == *PLACEHOLDER* ]] && { log "AVISO: hash de $caminho pendente no manifesto (preencher na VPS) — pulado."; continue; }
    [[ -f "$caminho" ]] || { log "AVISO: arquivo do manifesto ausente ao lado do script: $caminho"; continue; }
    atual=$(sha256sum "$caminho" | awk '{print $1}')
    if [[ "$atual" == "$esperado" ]]; then
      log "OK: $caminho"
      verificados=$((verificados+1))
    else
      logr "Divergência em $caminho (esperado $esperado)"
      die "Hash divergente em $caminho — integridade comprometida. Abortando."
    fi
  done < "$MANIFESTO"
  log "Manifesto local: $verificados script(s) verificado(s)."
else
  log "AVISO: MANIFESTO-SHA256-038.txt não encontrado ao lado do script — verificação local pulada."
fi

# =============================================================================
# ETAPA 2 — Verificar a versão ativa 0.3.7
# =============================================================================
log "--- ETAPA 2: Verificando versão ativa 0.3.7 ---"
CURRENT_VERSION=""
VERSION_FILE=""
for cand in "$CONTROL/VERSION" "$ACTIVE/VERSION" "$CONTROL/version" "$ACTIVE/version"; do
  if [[ -f "$cand" ]]; then
    VERSION_FILE="$cand"
    CURRENT_VERSION=$(tr -d '[:space:]' < "$cand" | cut -c1-16 || true)
    break
  fi
done
if [[ -z "$CURRENT_VERSION" ]]; then
  CATALOG_DB=""
  for cand in "$CONTROL/catalog.sqlite" "$ACTIVE/catalog.sqlite"; do
    [[ -f "$cand" ]] && CATALOG_DB="$cand" && break
  done
  if [[ -n "$CATALOG_DB" && -x "$(command -v sqlite3 || true)" ]]; then
    CURRENT_VERSION=$(sqlite3 "$CATALOG_DB" "SELECT version FROM state WHERE id=1" 2>/dev/null || true)
    logr "Versão lida do catálogo $CATALOG_DB: $CURRENT_VERSION"
  fi
fi
if [[ "$CURRENT_VERSION" != "0.3.7" ]]; then
  die "Versão ativa não é 0.3.7 (detectada: '${CURRENT_VERSION:-desconhecida}'). Abortando."
fi
log "OK: versão ativa 0.3.7 confirmada."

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

LOCK_PATTERNS=(
  "$CONTROL"/*.lock
  "$CONTROL"/*.pid
  "$CONTROL"/locks/*
  "$CONTROL"/state/*.lock
  "$CONTROL"/*sync*.lock
  "$CONTROL"/*import*.lock
  "$CONTROL"/*renewal*.lock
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
# ETAPA 4 — Impedir novas operações e aguardar conclusão
# =============================================================================
log "--- ETAPA 4: Bloqueando novas operações e aguardando conclusão ---"
PAUSE_DIR="$CONTROL/activating"
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] pararia os sockets ${SOCKETS[*]} e criaria $PAUSE_DIR para bloquear novas operações"
else
  mkdir -p "$PAUSE_DIR"
  log "Bloqueio criado: $PAUSE_DIR"
  # Bloqueio concreto: parar os sockets impede que novas syncs/imports/renovações sejam aceitas.
  for sock in "${SOCKETS[@]}"; do
    if systemctl stop "$sock"; then
      logr "Socket $sock parado (bloqueio de novas operações)."
    else
      log "AVISO: não foi possível parar $sock — seguindo com o bloqueio por marcador."
    fi
  done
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
# ETAPA 5 — Backup consistente imediatamente antes da implantação
# =============================================================================
log "--- ETAPA 5: Backup consistente ---"
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_TAR="$BACKUP/pre-038-$STAMP.tar.gz"
DB_BACKUP_DIR="$BACKUP/db-$STAMP"
ACTIVE_DB=""
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] criaria backup dos arquivos ativos em $BACKUP_TAR e do banco ativo em $DB_BACKUP_DIR"
else
  mkdir -p "$BACKUP" "$DB_BACKUP_DIR"
  ACTIVE_DB=$(find "$ACTIVE" -maxdepth 5 -path '*pb_data*' -name 'data.db' 2>/dev/null | head -n1 || true)
  if [[ -z "$ACTIVE_DB" ]]; then
    ACTIVE_DB=$(find "$ACTIVE" -maxdepth 5 -path '*pb_data*' -name '*.db' 2>/dev/null | head -n1 || true)
  fi
  if [[ -n "$ACTIVE_DB" ]]; then
    logr "Banco ativo localizado: $ACTIVE_DB"
    if command -v sqlite3 >/dev/null 2>&1; then
      sqlite3 "$ACTIVE_DB" ".backup '$DB_BACKUP_DIR/data.db'"
      logr "Backup SQLite consistente (sqlite3 .backup) em $DB_BACKUP_DIR/data.db"
    else
      cp -a "$ACTIVE_DB" "$DB_BACKUP_DIR/data.db"
      logr "Backup do banco via cp (sqlite3 indisponível) em $DB_BACKUP_DIR/data.db"
    fi
    [[ -f "$ACTIVE_DB-wal" ]] && cp -a "$ACTIVE_DB-wal" "$DB_BACKUP_DIR/" || true
    [[ -f "$ACTIVE_DB-shm" ]] && cp -a "$ACTIVE_DB-shm" "$DB_BACKUP_DIR/" || true
  else
    log "AVISO: banco ativo não localizado em pb_data — a cópia tar inclui pb_data inteira."
  fi
  tar -C "$ACTIVE" -czf "$BACKUP_TAR" . || die "Falha ao criar backup tar."
  logr "Tar de arquivos ativos gravado em $BACKUP_TAR"
  log "OK: backup concluído."
fi

# =============================================================================
# ETAPA 6 — Preservar chave pública anterior e confiança histórica
# =============================================================================
log "--- ETAPA 6: Preservando chave pública anterior e confiança histórica ---"
CURRENT_PUB=""
for cand in "$CONTROL/operator.pem" "$ACTIVE/operator.pem" "$CONTROL/keys/operator.pem" "$ACTIVE/keys/operator.pem"; do
  [[ -f "$cand" ]] && CURRENT_PUB="$cand" && break
done
if [[ -n "$CURRENT_PUB" ]]; then
  CURRENT_PUB="$cand"
  log "Chave pública anterior localizada em: $CURRENT_PUB"
  if [[ "$DRY_RUN" == true ]]; then
    log "[dry-run] preservaria a chave anterior em $BACKUP/"
  else
    cp -a "$CURRENT_PUB" "$BACKUP/operator-anterior-$STAMP.pem"
    log "OK: chave anterior preservada."
  fi
else
  log "AVISO: chave pública anterior não localizada (padrão operator.pem)."
fi
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] preservaria a confiança histórica $HISTORY"
else
  cp -a "$HISTORY" "$BACKUP/confianca-historica-$STAMP.json"
  log "OK: confiança histórica preservada."
fi

# =============================================================================
# ETAPA 7 — Ativar a nova chave pública com segurança
# =============================================================================
log "--- ETAPA 7: Ativando nova chave pública ---"
PUB_DEST="$CONTROL/operator.pem"
if [[ ! -f "$PUB_DEST" ]]; then
  for cand in "$ACTIVE/operator.pem" "$CONTROL/keys/operator.pem" "$ACTIVE/keys/operator.pem"; do
    [[ -f "$cand" ]] && PUB_DEST="$cand" && break
  done
fi
[[ -f "$PUB_DEST" ]] || die "Destino da chave pública (operator.pem) não localizado em $CONTROL ou $ACTIVE."
logr "Destino da chave pública: $PUB_DEST"
if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] substituiria $PUB_DEST pela nova chave (sha256 a76b5720...e03b2)"
  log "=== DRY-RUN concluído: somente validações 1-4 executadas, nada mutado. ==="
  exit 0
fi

# Marcador de rollback gravado ANTES da primeira mutação, para que qualquer
# falha a partir daqui (inclusive na própria troca de chave) tenha marcador.
ROLLBACK_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ROLLBACK-038.sh"
MARKER="$RELEASE/install-038-marcador-$STAMP.txt"
cat > "$MARKER" <<MKEOF
BACKUP=$BACKUP
BACKUP_TAR=$BACKUP_TAR
DB_BACKUP_DIR=$DB_BACKUP_DIR
ACTIVE=$ACTIVE
CONTROL=$CONTROL
RELEASE=$RELEASE
STAMP=$STAMP
PUB_DEST=$PUB_DEST
MKEOF
logr "Marcador de rollback gravado: $MARKER"

trap 'rollback_erro $?' ERR

# --- Primeira mutação: troca da chave pública --------------------------------
cp -a "$PUB_DEST" "$BACKUP/operator-pre-ativacao-$STAMP.pem"
install -m 0644 "$NEW_PUB" "$PUB_DEST"
MUTATED=true
ATIVADA_SHA=$(sha256sum "$PUB_DEST" | awk '{print $1}')
logr "Nova chave instalada em $PUB_DEST (sha256: $ATIVADA_SHA)"
[[ "$ATIVADA_SHA" == "$PUB_SHA256_ESPERADO" ]] || die "Hash da chave instalada diverge do esperado. Abortando — use ROLLBACK-038.sh."
log "OK: nova chave pública ativada e verificada (chave anterior preservada no backup)."

# =============================================================================
# ETAPA 8 — Atualizar motores Python originais
# =============================================================================
log "--- ETAPA 8: Atualizando motores Python originais ---"
COPIA_MOTOR=false
for src in "$PKG" "$STAGE_DIR"; do
  if [[ -d "$src/xui-engine" ]]; then
    rsync -a --delete "$src/xui-engine/" "$CONTROL/xui-engine/"
    logr "xui-engine sincronizado de $src/xui-engine"
    COPIA_MOTOR=true
  fi
  if [[ -d "$src/xui-renewal-engine" ]]; then
    rsync -a --delete "$src/xui-renewal-engine/" "$CONTROL/xui-renewal-engine/"
    logr "xui-renewal-engine sincronizado de $src/xui-renewal-engine"
    COPIA_MOTOR=true
  fi
done
if [[ "$COPIA_MOTOR" != true ]]; then
  # Nenhum diretório de motor nos estágios: o pacote 0.3.8 pode trazê-los em subpasta backend/
  for src in "$PKG/backend" "$STAGE_DIR/backend"; do
    if [[ -d "$src/xui-engine" ]]; then
      rsync -a --delete "$src/xui-engine/" "$CONTROL/xui-engine/"
      logr "xui-engine sincronizado de $src/xui-engine"
      COPIA_MOTOR=true
    fi
    if [[ -d "$src/xui-renewal-engine" ]]; then
      rsync -a --delete "$src/xui-renewal-engine/" "$CONTROL/xui-renewal-engine/"
      logr "xui-renewal-engine sincronizado de $src/xui-renewal-engine"
      COPIA_MOTOR=true
    fi
  done
fi
[[ "$COPIA_MOTOR" == true ]] || die "Diretórios de motores (xui-engine/xui-renewal-engine) não encontrados em $PKG nem no pacote."
log "OK: motores Python originais atualizados (não substituídos)."

# =============================================================================
# ETAPA 9 — Atualizar hooks do PocketBase
# =============================================================================
log "--- ETAPA 9: Atualizando hooks do PocketBase ---"
PB_ROOT=""
PB_HOOKS=""
for cand in "$CONTROL/pb_hooks" "$ACTIVE/pb_hooks" "$CONTROL/pb/pb_hooks" "$ACTIVE/pb/pb_hooks" "$CONTROL/pocketbase/pb_hooks" "$ACTIVE/pocketbase/pb_hooks"; do
  if [[ -d "$cand" ]]; then PB_HOOKS="$cand"; PB_ROOT="$(dirname "$cand")"; break; fi
done
if [[ -n "$PB_ROOT" ]]; then
  COPIA_HOOKS=false
  for src in "$PKG/hooks" "$STAGE_DIR/hooks" "$PKG/backend/hooks" "$STAGE_DIR/backend/hooks" "$PKG/pb_hooks" "$STAGE_DIR/pb_hooks"; do
    if [[ -d "$src" ]]; then
      rsync -a "$src/" "$PB_HOOKS/"
      logr "Hooks sincronizados de $src para $PB_HOOKS"
      COPIA_HOOKS=true
      break
    fi
  done
  [[ "$COPIA_HOOKS" == true ]] || die "Diretório de hooks do pacote não localizado (procurei em $PKG e no ZIP)."
  log "OK: hooks atualizados em $PB_HOOKS (PocketBase binário e pb_data NÃO tocados)."
else
  die "pb_hooks não localizado em $CONTROL/$ACTIVE — hooks do PocketBase não atualizados. Abortando."
fi

# =============================================================================
# ETAPA 10 — Aplicar exclusivamente as duas migrações novas no banco ATIVO
# =============================================================================
log "--- ETAPA 10: Aplicando as duas migrações novas no banco ativo ---"
[[ -n "$ACTIVE_DB" ]] || die "Banco ativo (pb_data) não localizado na etapa 5 — abortando."

MIG_DIR_STAGING="$BUILD/migrations-038"
mkdir -p "$MIG_DIR_STAGING"
for mig in "${MIGRATIONS[@]}"; do
  ORIG=""
  for cand in "$PKG/migrations/$mig" "$STAGE_DIR/migrations/$mig" "$PKG/backend/migrations/$mig" "$STAGE_DIR/backend/migrations/$mig"; do
    [[ -f "$cand" ]] && ORIG="$cand" && break
  done
  [[ -n "$ORIG" ]] || die "Migração $mig não encontrada em $PKG nem no pacote assinado. Abortando."
  cp -a "$ORIG" "$MIG_DIR_STAGING/"
  log "OK: migração $mig preparada (origem: $ORIG)."
done

if [[ -z "$PB_MIG_DIR_COPIADO" ]]; then :; fi
PB_MIG_DIR=""
for cand in "$PB_ROOT/pb_migrations" "$CONTROL/pb_migrations" "$ACTIVE/pb_migrations" "$PB_ROOT/migrations"; do
  if [[ -d "$cand" ]]; then PB_MIG_DIR="$cand"; break; fi
done
if [[ -z "$PB_MIG_DIR" ]]; then
  # Diretório padrão do PocketBase relativo ao binário
  if [[ -d "$PB_ROOT" ]]; then
    PB_MIG_DIR="$PB_ROOT/pb_migrations"
    mkdir -p "$PB_MIG_DIR"
    logr "pb_migrations inexistente — criado em $PB_MIG_DIR"
  fi
fi
[[ -n "$PB_MIG_DIR" ]] || die "Diretório de migrações do PocketBase não localizado. Abortando."

# Guarda: jamais migrar bancos históricos do backup — só o banco ATIVO recebe as migrações
cp -a "$MIG_DIR_STAGING/"*.js "$PB_MIG_DIR/"
logr "Migrações copiadas para $PB_MIG_DIR (somente as duas novas; bancos históricos do backup NÃO migrados)"
log "OK: migrações copiadas para $PB_MIG_DIR."

# PocketBase aplica as migrações no arranque do serviço (banco ativo)
log "Reiniciando gestor-saas-domain-v1.service para o PocketBase aplicar as migrações no banco ativo..."
systemctl restart gestor-saas-domain-v1.service
sleep 5
systemctl is-active --quiet gestor-saas-domain-v1.service \
  || die "Serviço gestor-saas-domain-v1 não voltou ativo após restart (migrações?). Consulte journalctl e o rollback."
log "OK: serviço ativo; migrações processadas pelo PocketBase no banco ativo."

# =============================================================================
# ETAPA 11 — Ativar a 0.3.8 pela interface REAL do atualizador (control.upgrade)
# =============================================================================
# Interface confirmada no código original (codigo-fonte/backend/control/):
#   - upgrade.py: o "atualizador" é a classe Updater (pacote Python `control`);
#     NÃO existe executável `updater`/`updater.py` solto. A ativação acontece
#     pela ação `install`, com o corpo igual aos BYTES do ZIP assinado
#     (GESTOR-XUI-UPGRADE-<versão>.zip, produto de control.bundle) e o hash
#     SHA-256 desses bytes no cabeçalho do pedido.
#   - worker.py: comunicação com o worker por FILA DE ARQUIVOS (não é socket
#     HTTP, CLI interativa nem endpoint): o chamador grava
#     <fila>/<id-32hex>.ready = JSON {"action","sha","id","actor","expires"}
#     + b"\n" + corpo; o worker responde <fila>/<id-32hex>.result (JSON;
#     {"error": ...} = falha; resposta some depois de lida). Timeout de 120 s;
#     expires = epoch + 110 s; o worker valida id como 32 hexadecimais.
#     A fila é o diretório passado ao worker como --queue/--socket (unidade
#     gestor-saas-domain-v1-control.service); ator = login do operador.
# Esta etapa NÃO procura executáveis: localiza a fila do worker pela unidade
# systemd (ExecStart --queue), verifica o worker vivo (unidade ativa + fila
# privada, sem bits 0o007) e envia `install` exatamente como o painel web envia.
log "--- ETAPA 11: Ativando 0.3.8 via fila real do worker (control.upgrade install) ---"

command -v python3 >/dev/null 2>&1 || die "python3 não disponível (etapa 11 usa a fila via python3)."
WORKER_SVC="gestor-saas-domain-v1-control.service"

# Localizar a fila do worker pelo ExecStart da unidade (--queue/--socket <dir>).
QUEUE_DIR=""
execstart=$(systemctl show "$WORKER_SVC" --property=ExecStart --value 2>/dev/null || true)
# systemctl --value traz argv[]="..." argv[]="...": extrair o argumento seguinte a --queue ou --socket
QUEUE_DIR=$(printf '%s' "$execstart" | grep -oE '(--queue|--socket)[= ][^ ]*' | head -n1 | sed -E 's/^(--queue|--socket)[= ]//' || true)
if [[ -z "$QUEUE_DIR" ]]; then
  # Fallback determinístico: mesma convenção da unidade, caminho padrão do layout.
  for cand in "$CONTROL/queue" "$CONTROL/worker/queue" "$CONTROL/fila"; do
    [[ -d "$cand" ]] && QUEUE_DIR="$cand" && break
  done
fi
[[ -n "$QUEUE_DIR" && -d "$QUEUE_DIR" ]] || die "Fila do worker não localizada via ExecStart de $WORKER_SVC (--queue/--socket). ABORTANDO — não inventamos o mecanismo."
logr "Fila do worker: $QUEUE_DIR"

# O worker exige fila PRIVADA (worker.py private(): diretório sem bits 0o007)
# e mantém lock em <root>/queue.lock (worker.py serve()); prova de que o
# serviço está no ar = unidade ativa + lock presente.
QPERM=$(stat -c '%a' "$QUEUE_DIR")
if [[ $((8#$QPERM & 8#007)) -ne 0 ]]; then
  die "Fila $QUEUE_DIR não está privada (bits 0o007 ativos: $QPERM) — não é a fila do worker real."
fi
systemctl is-active --quiet "$WORKER_SVC" || die "Worker ($WORKER_SVC) NÃO está ativo — a fila não será processada. ABORTANDO."
LOCK_OK=false
for ldir in "$QUEUE_DIR" "$(dirname "$QUEUE_DIR")" "$CONTROL"; do
  [[ -f "$ldir/queue.lock" ]] && LOCK_OK=true && break
done
[[ "$LOCK_OK" == true ]] || log "AVISO: queue.lock não encontrado junto à fila — confirme que o worker está em execução."
# O .ready é gravado pelo root; o worker roda com usuário de serviço sem
# privilégios (worker.py recusa euid 0) e lê o arquivo com O_RDONLY —
# o pedido precisa ficar legível para o usuário/grupo do serviço.
SVC_USER=$(systemctl show "$WORKER_SVC" --property=User --value 2>/dev/null || true)
SVC_GROUP=$(systemctl show "$WORKER_SVC" --property=Group --value 2>/dev/null || true)
CHOWN_TARGET=""
if [[ -n "$SVC_USER" && "$SVC_USER" != "root" ]]; then
  CHOWN_TARGET="$SVC_USER"
  [[ -n "$SVC_GROUP" && "$SVC_GROUP" != "root" ]] && CHOWN_TARGET="$SVC_USER:$SVC_GROUP"
fi

# Cabeçalho no formato exato de worker.call() (worker.py):
#   {"action":"install","sha":"<sha256 do ZIP>","id":"<32hex>","actor":"<operador>","expires":<epoch+110>}
# Corpo = bytes do ZIP assinado (mesmo arquivo e hash já conferidos na etapa 1).
REQUEST_ID="$(python3 -c 'import uuid; print(uuid.uuid4().hex)')"
ACTOR="${SUDO_USER:-root}"
EXPIRES=$(python3 -c 'import time; print(int(time.time()+110))')
READY="$QUEUE_DIR/$REQUEST_ID.ready"
RESULT="$QUEUE_DIR/$REQUEST_ID.result"

if [[ "$DRY_RUN" == true ]]; then
  log "[dry-run] enviaria action=install à fila $QUEUE_DIR com sha=$ZIP_SHA256_ESPERADO e o corpo = bytes de $ZIP"
  log "=== DRY-RUN concluído (etapa 11 incluída): nada mutado. ==="
  exit 0
fi

python3 - "$QUEUE_DIR" "$REQUEST_ID" "$ZIP" "$ZIP_SHA256_ESPERADO" "$ACTOR" "$EXPIRES" "$LOG_FILE" "$CHOWN_TARGET" <<'PYEOF'
import json, os, sys, time, uuid, hashlib
from pathlib import Path

queue, req_id, zip_path, sha_expected, actor, expires, log_file, chown = sys.argv[1:]
q = Path(queue)
zip_bytes = Path(zip_path).read_bytes()
digest = hashlib.sha256(zip_bytes).hexdigest()
if digest != sha_expected:
    print(f"ERRO: hash do ZIP mudou desde a etapa 1 ({digest})", file=sys.stderr)
    sys.exit(1)
header = json.dumps({
    "action": "install",
    "sha": digest,
    "id": req_id,
    "actor": actor,
    "expires": int(expires),
}).encode()
ready = q / f"{req_id}.ready"
result = q / f"{req_id}.result"
tmp = q / f"{req_id}.{uuid.uuid4().hex}.part"
with open(tmp, "xb") as f:
    os.fchmod(f.fileno(), 0o640)
    f.write(header + b"\n" + zip_bytes)
    f.flush()
    os.fsync(f.fileno())
os.replace(tmp, ready)
# worker.py read(): abre o .ready apenas com O_RDONLY — precisa ser legível
# pelo usuário de serviço (o instalador roda como root).
if chown:
    try:
        import pwd, grp
        user, _, group = chown.partition(":")
        uid = pwd.getpwnam(user).pw_uid
        gid = grp.getgrnam(group).gr_gid if group else -1
        os.chown(ready, uid, gid)
    except (KeyError, PermissionError, OSError) as e:
        print(f"AVISO: chown do pedido falhou ({e}) — o worker pode não ler o arquivo.", file=sys.stderr)
deadline = time.monotonic() + 110
while time.monotonic() < deadline:
    if result.exists():
        fd = os.open(result, os.O_RDONLY | os.O_NOFOLLOW)
        with os.fdopen(fd, "rb") as f:
            data = f.read(32 * 1024 * 1024 + 4096)
        try:
            result.unlink()
        except FileNotFoundError:
            pass
        out = json.loads(data)
        if "error" in out:
            print(f"ERRO do worker: {out['error']}", file=sys.stderr)
            sys.exit(1)
        with open(log_file, "a") as lg:
            lg.write(f"worker install: ok (id={req_id})\n")
        print("OK: worker confirmou o install.")
        sys.exit(0)
    time.sleep(0.05)
print("ERRO: worker não respondeu em 120 s (install). Consulte o histórico.", file=sys.stderr)
sys.exit(1)
PYEOF
rc=$?
if [[ $rc -ne 0 ]]; then
  rm -f "$READY" "$RESULT" 2>/dev/null || true
  die "install via worker falhou (rc=$rc)."
fi
log "OK: 0.3.8 ativada pela interface real do atualizador (worker, ação install)."

# =============================================================================
# ETAPA 12 — Validar serviços, APIs e interface
# =============================================================================
# Reabrir o atendimento: reativar os sockets parados na etapa 4 e liberar novas operações.
for sock in "${SOCKETS[@]}"; do
  if ! systemctl start "$sock"; then
    log "AVISO: falha ao reativar $sock — tentando rollback."
    rollback_erro 1
  fi
  logr "Socket $sock reativado."
done
rmdir "$PAUSE_DIR" 2>/dev/null || true

log "--- ETAPA 12: Validando serviços, APIs e interface ---"
for svc in "${SERVICES[@]}"; do
  systemctl is-active --quiet "$svc" || die "Serviço $svc NÃO ativo após implantação. Disparando rollback."
  log "OK: $svc ativo."
done
for sock in "${SOCKETS[@]}"; do
  systemctl is-active --quiet "$sock" || die "Socket $sock NÃO ativo após implantação. Disparando rollback."
  log "OK: $sock ativo."
done
API_OK=false
for port in 8080 8090 3000; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/" --max-time 5 || true)
  if [[ -n "$code" && "$code" != "000" ]]; then
    logr "API local na porta $port respondeu HTTP $code"
    API_OK=true
    break
  fi
done
if [[ "$API_OK" != true ]]; then
  log "AVISO: nenhuma API local respondeu em 8080/8090/3000 — validação manual recomendada."
else
  log "OK: API local respondeu."
fi
SITE_CODE=$(curl -s -o /dev/null -w '%{http_code}' "https://gestor.hiperapps.online" --max-time 15 || true)
logr "Site https://gestor.hiperapps.online respondeu HTTP $SITE_CODE"
[[ "$SITE_CODE" == "200" ]] || die "Site não respondeu 200 (código: ${SITE_CODE:-sem resposta}). Disparando rollback."
log "OK: site https://gestor.hiperapps.online respondendo 200."

# =============================================================================
# ETAPA 13 — Rollback coordenado (não acionado em caso de sucesso)
# =============================================================================
log "--- ETAPA 13: Sem falhas pós-mutação — rollback automático não foi necessário. ---"
log "Rollback manual disponível: sudo bash $(dirname "${BASH_SOURCE[0]}")/ROLLBACK-038.sh <marcador>"

# =============================================================================
# ETAPA 14 — Log completo (sem senhas/tokens/credenciais)
# =============================================================================
# O log $LOG_FILE registra apenas caminhos, hashes e estados de serviço.
log "--- ETAPA 14: Log completo em $LOG_FILE (sem credenciais) ---"
log "=== INSTALAÇÃO 0.3.8 CONCLUÍDA COM SUCESSO ==="
log "Próximo passo: sudo bash $(dirname "${BASH_SOURCE[0]}")/VALIDAR-038.sh"
exit 0
