# README-038.md — Instalador definitivo da atualização 0.3.7 → 0.3.8 do Gestor XUI

Projeto: **github.com/hipertv/tuti** (NÃO recriar o projeto; evoluir apenas o existente).
Site: https://gestor.hiperapps.online · Ambiente-alvo: Ubuntu 24.04.5 LTS, PocketBase 0.40.6, Node.js 24.22.3.

Este instalador foi escrito **exclusivamente como arquivos deste projeto** (pasta `installers/038/`), para o dono baixar, o ChatGPT auditar via MCP e **só depois** executar na VPS. Nada roda na VPS a partir daqui; nada é publicado.

---

## Conteúdo da pasta

| Arquivo                    | Papel                                                                                                                                    |
| -------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- |
| `INSTALAR-038.sh`          | Instalador principal — 14 etapas da especificação, `set -euo pipefail`, root-check, log com timestamp, `--dry-run` e rollback automático |
| `ROLLBACK-038.sh`          | Rollback coordenado: restaura banco ativo, hooks, motores Python, chave anterior e serviços — sem tocar nos bancos históricos            |
| `VALIDAR-038.sh`           | Validação pós-implantação (somente leitura): versão 0.3.8, serviços, sockets, integridade do banco, migrações, chave e site              |
| `MANIFESTO-SHA256-038.txt` | Manifesto de integridade: hashes fornecidos pelo dono (ZIP e chave pública) + placeholders a preencher na VPS para os scripts            |

## Caminhos reais usados (fixos, sem inventar outros)

```
BASE=/opt/gestor-saas-multiagente
ACTIVE=/opt/gestor-saas-multiagente/domain-v1
CONTROL=/opt/gestor-saas-multiagente/domain-v1/saas-control
BUILD=/var/tmp/gestor038-build.9uCVIQ2n
PKG=/opt/gestor-saas-multiagente/preparacao-038-r2-nQJa1IZg
RELEASE=/opt/gestor-saas-multiagente/release-038-TBD8N5ur
ZIP=/opt/gestor-saas-multiagente/release-038-TBD8N5ur/GESTOR-XUI-UPGRADE-0.3.8.zip
NEW_PUB=/root/gestor-assinatura-038-lIkjBkGy/operator.pem
HISTORY=/opt/gestor-saas-multiagente/release-038-TBD8N5ur/confianca-historica-preparada.json
BACKUP=/root/gestor-backup-038-4a004sXc
```

Este bloco é referência para auditoria; os scripts usam exatamente estes valores.

## Comando único para executar a instalação (CAT documentado)

Transferir a pasta `installers/038/` para a VPS (ex.: `/root/installers-038/`) e executar **UM único comando** como root:

```bash
sudo bash /root/installers-038/INSTALAR-038.sh
```

Recomendado antes da execução real: `sudo bash /root/installers-038/INSTALAR-038.sh --dry-run` (executa apenas as validações 1–4, sem mutar nada).

## Fluxo das 14 etapas (o que o INSTALAR faz)

1. **Manifests e hashes** — SHA-256 do ZIP e da chave pública contra os valores fornecidos; conferência dos scripts contra `MANIFESTO-SHA256-038.txt` (placeholders são pulados com aviso até serem preenchidos na VPS).
2. **Versão ativa 0.3.7** — lê `VERSION`/`version` em `$CONTROL`/`$ACTIVE`; aborta se não for 0.3.7.
3. **Operações em andamento** — detecta locks/pids em `$CONTROL` e processos ativos (`xui_sync`, `xui_import`, `xui_renewal`, `xui_engine`, `xui_gateway`).
4. **Bloqueio** — cria `$CONTROL/activating` e **para os sockets** `gestor-xui-gateway.socket` e `gestor-xui-renewal.socket`; aguarda (timeout 600 s) a conclusão das operações existentes.
5. **Backup consistente** — `sqlite3 .backup` do banco ativo + tar completo de `$ACTIVE` em `/root/gestor-backup-038-4a004sXc/`.
6. **Chave anterior e confiança histórica** — copiados para o backup antes de qualquer troca.
7. **Nova chave pública** — instalada em `operator.pem` (destino detectado em `$CONTROL`/`$ACTIVE`), hash pós-instalação re-verificado. A partir daqui qualquer falha dispara rollback automático.
8. **Motores Python** — `rsync` de `xui-engine`/`xui-renewal-engine` do pacote para `$CONTROL` (atualiza, **não substitui**).
9. **Hooks do PocketBase** — `rsync` da pasta de hooks do pacote para o `pb_hooks` existente (binário PocketBase e `pb_data` NÃO tocados).
10. **Migrações** — APENAS `1796220012_xui_sync_runs_progress.js` e `1796220013_xui_sync_import_mappings.js`, copiadas para `pb_migrations` do ativo; restart do serviço para o PocketBase aplicá-las no banco **ATIVO** (bancos históricos do backup jamais migrados).
11. **Atualizador assinado original** — localizado por preflight em `ACTIVE/CONTROL/PKG/pacote` (candidatos + `find` por `updater`/`updater.py`/`atualizador*`); se não achar, **ABORTA com mensagem clara em PT-BR** (não inventa interfaces). Executa `--help` primeiro (sanidade) e depois o binário/script sem argumentos inventados.
12. **Validação** — serviços + sockets ativos, API local (8080/8090/3000), site respondendo 200; sockets reabertos e bloqueio removido.
13. **Rollback automático** — `trap ERR` + `die()` acionam `ROLLBACK-038.sh` com o marcador gravado antes da mutação.
14. **Log** — tudo em `$RELEASE/INSTALAR-038-<timestamp>.log`, apenas caminhos/hashes/estados — **sem senhas, tokens ou credenciais**.

## O QUE foi testado NESTE ambiente (honesto)

- Revisão manual linha a linha (4 rodadas: sintaxe, fluxo de falha/rollback, alinhamento com o manifesto, caminhos da especificação).
- Consulta ao repositório original (`github.com/hipertv/tuti`) apenas como referência de convenções (pacotes assinados Ed25519 + manifestos; migrations em JS) — nenhum caminho foi inventado a partir dela.
- **Verificação sintática:** este ambiente de geração **não dispõe de shell** — `bash -n` e `shellcheck` NÃO puderam ser executados aqui. Executar na VPS (ou na auditoria MCP) ANTES de qualquer uso:
  ```bash
  bash -n INSTALAR-038.sh && bash -n ROLLBACK-038.sh && bash -n VALIDAR-038.sh
  ```
  e, se disponível, `shellcheck` nos três scripts.

## O QUE NÃO pôde ser testado neste ambiente (explícito)

- **Execução real em Ubuntu 24.04.5** — não executado aqui.
- **systemd** (`systemctl stop/start/restart/is-active`, sockets) — não executado aqui.
- **PocketBase 0.40.6** — nenhuma migração foi aplicada; nenhum banco foi tocado.
- **Atualizador assinado original** — não localizado nem executado; o preflight de localização não pôde ser provado.
- **Rollback real** — nunca disparado contra falha real.
- **Hashes SHA-256 dos próprios scripts** — não calculáveis aqui (não há acesso ao byte-exato do arquivo transferido); placeholders no manifesto a preencher na VPS com o comando documentado nele.
- **O ZIP R2** não está anexado a este chat: os scripts o consomem direto no caminho `ZIP` da VPS; componentes ausentes no R2 (motores/hooks/migrações) são buscados por preflight em `PKG` e, se ausentes, **abortam com mensagem clara** — nada é inventado.

## Regras inegociáveis do dono (transcritas como guardas nos scripts)

- Não recriar o projeto; preservar o layout.
- Não substituir PocketBase nem motores Python (apenas atualizar).
- **NÃO instalar Skip Cloud na VPS**; não alterar Nginx nem firewall.
- Não interferir nos outros projetos hospedados na VPS (rollback e backup agem só dentro de `$ACTIVE`).
- Não desativar a verificação de assinatura; não solicitar chave privada nem senha.
- Não substituir bancos por vazios; não migrar os 24 bancos históricos do backup.
- Não executar alterações na VPS de produção a partir daqui.
- Não modificar arquivos fora do escopo do Gestor.

## Auditoria sugerida (ChatGPT via MCP)

1. Conferir se os caminhos do bloco acima batem com a especificação do dono (especialmente `HISTORY`).
2. Rodar `bash -n` e `shellcheck` nos três scripts.
3. Revisar a etapa 11 (atualizador): os candidatos de preflight são plausíveis? Há outro nome conhecido do atualizador?
4. Confirmar se a etapa 10 está de acordo com a política do PocketBase 0.40.6 (migrações aplicadas no arranque).
5. Preencher os placeholders do manifesto após a auditoria.
