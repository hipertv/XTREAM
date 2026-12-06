# README-038.md — Instalador definitivo da atualização 0.3.7 → 0.3.8 do Gestor XUI

Projeto: **github.com/hipertv/tuti** (NÃO recriar o projeto; evoluir apenas o existente).
Site: https://gestor.hiperapps.online · Ambiente-alvo: Ubuntu 24.04.5 LTS, PocketBase 0.40.6, Node.js 24.22.3.

Este instalador foi escrito **exclusivamente como arquivos deste projeto** (pasta `installers/038/`), para o dono baixar, o ChatGPT auditar via MCP e **só depois** executar na VPS. Nada roda na VPS a partir daqui; nada é publicado.

---

## Conteúdo da pasta

| Arquivo                    | Papel                                                                                                                                                                                 |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `INSTALAR-038.sh`          | Instalador principal — 14 etapas da especificação, `set -euo pipefail`, root-check, log com timestamp, `--dry-run` e rollback automático                                              |
| `ROLLBACK-038.sh`          | Rollback coordenado: restaura banco ativo (com conferência de integridade), arquivos, chave anterior, confiança histórica e catálogo do atualizador — sem tocar nos bancos históricos |
| `VALIDAR-038.sh`           | Validação pós-implantação (somente leitura): versão 0.3.8 (arquivo VERSION **e** catálogo do atualizador), serviços, sockets, integridade do banco, migrações, chave e site           |
| `MANIFESTO-SHA256-038.txt` | Manifesto de integridade: hashes fornecidos pelo dono (ZIP e chave pública) + hashes dos scripts (definitivos após rodar `GERAR-ZIP-038.py`)                                          |
| `GERAR-ZIP-038.py`         | Gerador — calcula os SHA-256 reais dos scripts, preenche o manifesto e cria `GESTOR-XUI-INSTALADOR-038.zip` (auditoria). Não integra o pacote auditado                                |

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

Recomendado antes da execução real: `sudo bash /root/installers-038/INSTALAR-038.sh --dry-run` (executa apenas as validações 1–4 e o envio simulado da etapa 11, sem mutar nada).

## Comando único para gerar o ZIP de auditoria (GESTOR-XUI-INSTALADOR-038.zip)

O ambiente em que os instaladores foram escritos **não executa código** (sem shell), portanto o ZIP e os hashes dos scripts são gerados por este comando (Python 3 padrão, sem dependências) — na própria pasta do projeto ou já na VPS:

```bash
python3 installers/038/GERAR-ZIP-038.py
```

Ele: (1) calcula o SHA-256 real dos quatro arquivos hasháveis; (2) preenche o `MANIFESTO-SHA256-038.txt` (substitui os `<PLACEHOLDER-SHA256-...>`); (3) cria `GESTOR-XUI-INSTALADOR-038.zip` um nível acima da pasta, contendo **exclusivamente** os cinco arquivos oficiais (o gerador fica de fora). Depois disso, o dono envia o ZIP ao auditor. Executar SEMPRE após a última edição de qualquer script (o hash cobre o conteúdo final).

## A interface REAL do atualizador (etapa 11) — lida do código original

Fonte: `github.com/hipertv/tuti`, árvore `codigo-fonte/backend/control/`. Constatado no código (não inventado):

- **`control.upgrade`** — o "atualizador" é a classe `Updater` do pacote Python `control`. **Não existe** executável `updater`/`updater.py`/`atualizador*`. O `Updater` mantém `catalog.sqlite` (tabela `state`, `id=1`, coluna `version` — fonte oficial da versão instalada), a árvore `current/`, os releases em `releases/` e os pacotes em `packages/`.
- **`control.bundle`** — produz o pacote assinado `GESTOR-XUI-UPGRADE-<versão>.zip` (manifesto Ed25519 + `manifest.sig`), que é exatamente o ZIP no caminho `ZIP` desta instalação.
- **Comunicação com o worker (`control.worker`)** — **fila de arquivos**, nem socket HTTP, nem CLI interativa, nem endpoint: o chamador grava `<fila>/<id-32hex>.ready` = JSON `{"action","sha","id","actor","expires"}` + `\n` + corpo; o worker responde `<fila>/<id-32hex>.result` (JSON; campo `error` = falha; a resposta é apagada após a leitura). Timeout de 120 s; `expires` = epoch + 110 s; o `id` precisa ter 32 hexadecimais. A fila é o diretório passado ao worker como `--queue`/`--socket` na unidade `gestor-saas-domain-v1-control.service`.
- **Ação `install`** — corpo = os bytes do ZIP assinado; `sha` = o SHA-256 desses bytes. É o mesmo pedido que o painel web (`web.py`) faz: `worker.call(sock, "install", bytes, sha, id, actor)`.
- **Participação do control.service** — é o serviço que roda o worker (`python3 -m control worker --root … --key … --db … --queue …`); a fila é descoberta pelo `ExecStart` da unidade (nada é procurado por tentativa).

A etapa 11 do `INSTALAR-038.sh` implementa exatamente esse protocolo: localiza a fila pelo `ExecStart`, exige a unidade ativa e a fila privada (sem bits `0o007`, como `worker.py private()` impõe), ajusta o dono do pedido para o usuário do serviço (o worker lê o `.ready` com `O_RDONLY` e recusa rodar como root) e envia `action=install` com o ZIP e o SHA-256 já conferidos na etapa 1, aguardando o `.result` por 120 s.

## Fluxo das 14 etapas (o que o INSTALAR faz)

1. **Manifests e hashes** — SHA-256 do ZIP e da chave pública contra os valores fornecidos; conferência dos scripts contra `MANIFESTO-SHA256-038.txt` (linhas PLACEHOLDER são puladas com aviso **e o instalador exige que sejam preenchidas** — nunca inventadas).
2. **Versão ativa 0.3.7** — lê `VERSION`/`version` em `$CONTROL`/`$ACTIVE`; se ausente, lê do catálogo do atualizador (`catalog.sqlite`, tabela `state`); aborta se não for 0.3.7.
3. **Operações em andamento** — detecta locks/pids em `$CONTROL` e processos ativos (`xui_sync`, `xui_import`, `xui_renewal`, `xui_engine`, `xui_gateway`).
4. **Bloqueio** — cria `$CONTROL/activating` e **para os sockets** `gestor-xui-gateway.socket` e `gestor-xui-renewal.socket`; aguarda (timeout 600 s) a conclusão das operações existentes.
5. **Backup consistente** — `sqlite3 .backup` do banco ativo + tar completo de `$ACTIVE` em `/root/gestor-backup-038-4a004sXc/`.
6. **Chave anterior e confiança histórica** — copiados para o backup antes de qualquer troca.
7. **Nova chave pública** — instalada em `operator.pem` (destino detectado em `$CONTROL`/`$ACTIVE`), hash pós-instalação re-verificado. A partir daqui qualquer falha dispara rollback automático.
8. **Motores Python** — `rsync` de `xui-engine`/`xui-renewal-engine` do pacote para `$CONTROL` (atualiza, **não substitui**).
9. **Hooks do PocketBase** — `rsync` da pasta de hooks do pacote para o `pb_hooks` existente (binário PocketBase e `pb_data` NÃO tocados).
10. **Migrações** — APENAS `1796220012_xui_sync_runs_progress.js` e `1796220013_xui_sync_import_mappings.js`, copiadas para `pb_migrations` do ativo; restart do serviço para o PocketBase aplicá-las no banco **ATIVO** (bancos históricos do backup jamais migrados).
11. **Atualizador real** — ativação pela fila do worker, ação `install`, conforme a seção anterior. **Sem busca de executáveis.**
12. **Validação** — serviços + sockets ativos, API local (8080/8090/3000), site respondendo 200; sockets reabertos e bloqueio removido.
13. **Rollback automático** — `trap ERR` + `die()` acionam `ROLLBACK-038.sh` com o marcador gravado antes da mutação.
14. **Log** — tudo em `$RELEASE/INSTALAR-038-<timestamp>.log`, apenas caminhos/hashes/estados — **sem senhas, tokens ou credenciais**.

## Rollback (ROLLBACK-038.sh) — o que é restaurado, em ordem

1. Serviços/sockets parados e **quiescência CONFIRMADA** — cada uma das unidades `gestor-saas-domain-v1.service` e `gestor-saas-domain-v1-control.service` verificada inativa, sockets inativos e **nenhum processo detendo o banco** (lsof → fuser → pgrep, inclusive WAL/SHM); se algo permanecer vivo, o rollback **aborta com mensagem em PT-BR e nada é removido**.
2. **Banco ativo**: WAL/SHM removidos SÓ DEPOIS da quiescência confirmada no passo 1, `sqlite3 .restore` do backup pré-implantação e `PRAGMA integrity_check` OBRIGATÓRIO (rollback interrompe se o banco restaurado não estiver íntegro).
3. **Árvore ativa** restaurada do tar de backup (hooks, motores, arquivos que deixaram de existir voltam) — escopo restrito a `$ACTIVE`.
4. **Chave pública anterior** reposta em `operator.pem`; **migrações novas removidas** de `pb_migrations` (evita re-aplicação no arranque) e **confirmação de que as tabelas novas saíram do banco** com o schema anterior (estado 0.3.7 consistente, não meios-migrado).
   4b. **Confiança histórica** reposta do backup (`confianca-historica-<STAMP>.json`) para a cópia ativa (idempotente: se já é idêntica, nada é feito).
5. Serviços reiniciados no estado 0.3.7.
6. Validação final: versão (arquivo VERSION **e** catálogo do atualizador), serviços, sockets, site.

## O QUE foi testado NESTE ambiente (honesto)

- Revisão manual linha a linha (sintaxe, fluxo de falha/rollback, alinhamento com o manifesto, caminhos da especificação).
- **Interface do atualizador confirmada por leitura do código original** (`codigo-fonte/backend/control/{upgrade,worker,bundle,__main__,web}.py` do repo `hipertv/tuti`): a etapa 11 replica o protocolo exato de `worker.call()`/`install` — nada inventado.
- **Verificação sintática: PENDENTE** — este ambiente de geração **não dispõe de shell**: `bash -n` e `shellcheck` NÃO puderam ser executados aqui. Executar na VPS (ou na auditoria MCP) ANTES de qualquer uso:
  ```bash
  bash -n INSTALAR-038.sh && bash -n ROLLBACK-038.sh && bash -n VALIDAR-038.sh
  ```
  e, se disponível, `shellcheck` nos três scripts. O mesmo vale para o `GERAR-ZIP-038.py` (`python3 -m py_compile GERAR-ZIP-038.py`).

## O QUE NÃO pôde ser testado neste ambiente (explícito)

- **Execução real em Ubuntu 24.04.5** — não executado aqui.
- **systemd** (`systemctl stop/start/restart/is-active`, sockets) — não executado aqui.
- **PocketBase 0.40.6** — nenhuma migração foi aplicada; nenhum banco foi tocado.
- **Fila do worker em runtime** — a etapa 11 segue o protocolo do código original, mas não foi possível enviar um pedido real daqui (não há VPS acessível nem shell); o `--dry-run` na VPS mostra o que seria enviado, sem mutar nada.
- **Rollback real** — nunca disparado contra falha real.
- **Hashes SHA-256 dos scripts e o ZIP** — não calculáveis aqui (sem execução de código); gerados pelo `GERAR-ZIP-038.py` com UM comando, documentado acima. **Nenhum hash foi inventado.**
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
2. Rodar `bash -n` e `shellcheck` nos três scripts e `python3 -m py_compile GERAR-ZIP-038.py`.
3. **Revisar a etapa 11 contra o código original**: `codigo-fonte/backend/control/worker.py` (protocolo `.ready`/`.result`, expires, fila privada) e `upgrade.py` (ação `install`) — confirmar que não há busca de executáveis e que o formato do pedido é o de `worker.call()`.
4. Confirmar se a etapa 10 está de acordo com a política do PocketBase 0.40.6 (migrações aplicadas no arranque).
5. Rodar `python3 GERAR-ZIP-038.py`, conferir o manifesto preenchido e validar o ZIP de auditoria (`sha256sum -c MANIFESTO-SHA256-038.txt`).
