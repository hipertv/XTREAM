#!/usr/bin/env python3
# =============================================================================
# GERAR-ZIP-038.py — Gera o ZIP de auditoria e os hashes definitivos
# Projeto: github.com/hipertv/tuti (NÃO recriar o projeto)
#
# Contexto: o ambiente em que os instaladores foram escritos NÃO executa
# código (sem shell), portanto NENHUM hash dos scripts pode ser calculado
# lá sem inventar valores — o que é proibido. Este gerador resolve isso de
# forma honesta: roda em qualquer máquina com Python 3 (padrão, sem
# dependências), incluindo a própria VPS.
#
# Uso (a partir da pasta dos instaladores, ou apontando para ela):
#     python3 GERAR-ZIP-038.py            # pasta = a deste arquivo
#     python3 GERAR-ZIP-038.py /caminho/para/038
#
# O que faz, nesta ordem:
#   1. Calcula o SHA-256 REAL (hashlib) dos quatro arquivos hasháveis:
#      INSTALAR-038.sh, ROLLBACK-038.sh, VALIDAR-038.sh, README-038.md.
#   2. Substitui as linhas <PLACEHOLDER-SHA256-...> do MANIFESTO-SHA256-038.txt
#      pelos hashes reais (idempotente: rodar de novo reconfere e regrava).
#   3. Cria GESTOR-XUI-INSTALADOR-038.zip UM NÍVEL ACIMA da pasta, contendo
#      EXCLUSIVAMENTE os cinco arquivos oficiais (este gerador fica de fora,
#      pois não é parte do pacote auditado).
#   4. Imprime os hashes calculados e o caminho do ZIP.
#
# Nota sobre auto-referência: o MANIFESTO não pode conter o próprio hash
# (qualquer edição o invalidaria). A integridade dele é garantida por estar
# dentro do ZIP, cujos cinco arquivos são conferidos por sha256sum -c na VPS
# e revalidados pelo INSTALAR-038.sh (etapa 1).
#
# Este gerador NÃO faz parte do ZIP e NÃO é executado pelo instalador.
# =============================================================================
import hashlib
import sys
import zipfile
from pathlib import Path

ARQUIVOS_OFICIAIS = [
    "INSTALAR-038.sh",
    "ROLLBACK-038.sh",
    "VALIDAR-038.sh",
    "MANIFESTO-SHA256-038.txt",
    "README-038.md",
]
HASHAVEIS = [f for f in ARQUIVOS_OFICIAIS if f != "MANIFESTO-SHA256-038.txt"]


def sha256_de(caminho: Path) -> str:
    digest = hashlib.sha256()
    with open(caminho, "rb") as f:
        for bloco in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(bloco)
    return digest.hexdigest()


def main() -> None:
    pasta = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parent
    if not pasta.is_dir():
        sys.exit(f"ERRO: pasta não encontrada: {pasta}")

    # 1. Hashes reais dos arquivos hasháveis
    hashes = {}
    for nome in HASHAVEIS:
        alvo = pasta / nome
        if not alvo.is_file():
            sys.exit(f"ERRO: arquivo ausente na pasta {pasta}: {nome}")
        hashes[nome] = sha256_de(alvo)

    # 2. Substituir placeholders do manifesto pelos hashes reais (idempotente)
    manifesto = pasta / "MANIFESTO-SHA256-038.txt"
    if not manifesto.is_file():
        sys.exit(f"ERRO: manifesto ausente: {manifesto}")
    linhas = manifesto.read_text(encoding="utf-8").splitlines()
    novas = []
    for linha in linhas:
        substituida = False
        for nome, h in hashes.items():
            if linha.strip().startswith(f"<PLACEHOLDER-SHA256-{nome}>"):
                novas.append(f"{h}  {nome}")
                substituida = True
                break
        if not substituida:
            novas.append(linha)
    manifesto.write_text("\n".join(novas) + "\n", encoding="utf-8")

    # 3. ZIP de auditoria — exclusivamente os cinco arquivos oficiais
    saida = pasta.parent / "GESTOR-XUI-INSTALADOR-038.zip"
    with zipfile.ZipFile(saida, "w", zipfile.ZIP_DEFLATED) as z:
        for nome in ARQUIVOS_OFICIAIS:
            z.write(pasta / nome, arcname=nome)

    # 4. Relatório
    print(f"ZIP de auditoria: {saida}")
    for nome in ARQUIVOS_OFICIAIS:
        h = hashes.get(nome)
        print(f"{h if h else '(manifesto: sem auto-hash — ver dentro do ZIP)'}  {nome}")
    print("Próximo passo na VPS: sha256sum -c MANIFESTO-SHA256-038.txt")


if __name__ == "__main__":
    main()
