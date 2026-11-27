#!/usr/bin/env python3
"""Preenche o Roteiro de Testes e o Guia de Ativação da Stone.

Junta três coisas:
  * os modelos .pptx baixados do Partner Hub;
  * `dados.json` — o que só o parceiro sabe (nome, StoneCode, contatos, URLs);
  * a pasta de evidências colhida por `tool/homologacao.ps1` (telas, operações
    com data/ATK e o manifest do APK).

    pip install python-pptx pillow
    python tool/homologacao/preencher.py \
        --roteiro roteiro-de-testes.pptx --guia guia-de-ativacao.pptx \
        --dados homologacao/dados.json --evidencias homologacao/evidencias \
        --saida homologacao

O que não houver (teste não feito, tela não colhida) fica em branco e é
listado no fim — nada é inventado.
"""
from __future__ import annotations

import argparse
import copy
import glob
import io
import json
import os
import sys
from datetime import datetime, timedelta, timezone

from PIL import Image, ImageDraw, ImageFont
from pptx import Presentation
from pptx.util import Emu, Pt

FALTAS: list[str] = []


def falta(texto: str) -> None:
    FALTAS.append(texto)


# ── texto ────────────────────────────────────────────────────────────────────
def por_texto(frame, linhas, tamanho=None, negrito=None):
    """Troca o texto mantendo a formatação do primeiro trecho do modelo."""
    if isinstance(linhas, str):
        linhas = [linhas]
    paragrafos = frame.paragraphs
    modelo_run = None
    for p in paragrafos:
        if p.runs:
            modelo_run = copy.deepcopy(p.runs[0]._r)
            break
    for p in paragrafos[1:]:
        p._p.getparent().remove(p._p)
    primeiro = paragrafos[0]
    for r in list(primeiro.runs):
        r._r.getparent().remove(r._r)
    for br in primeiro._p.findall('{http://schemas.openxmlformats.org/drawingml/2006/main}br'):
        primeiro._p.remove(br)
    alvo = primeiro
    for i, linha in enumerate(linhas):
        if i > 0:
            novo = copy.deepcopy(primeiro._p)
            for filho in list(novo):
                if filho.tag.endswith('}r') or filho.tag.endswith('}br'):
                    novo.remove(filho)
            alvo._p.addnext(novo)
            alvo = frame.paragraphs[i]
        if modelo_run is not None:
            r = copy.deepcopy(modelo_run)
            fim = alvo._p.find('{http://schemas.openxmlformats.org/drawingml/2006/main}endParaRPr')
            if fim is not None:
                fim.addprevious(r)
            else:
                alvo._p.append(r)
            run = alvo.runs[-1]
            run.text = linha
        else:
            run = alvo.add_run()
            run.text = linha
        if tamanho is not None:
            run.font.size = Pt(tamanho)
        if negrito is not None:
            run.font.bold = negrito


def celula(tabela, linha, texto, tamanho=9):
    c = tabela.cell(linha, 1)
    por_texto(c.text_frame, str(texto).split('\n'), tamanho=tamanho)
    c.text_frame.word_wrap = True


def forma(slide, shape_id):
    def anda(shapes):
        for s in shapes:
            if s.shape_id == shape_id:
                return s
            if s.shape_type == 6:
                achou = anda(s.shapes)
                if achou is not None:
                    return achou
        return None

    achou = anda(slide.shapes)
    if achou is None:
        raise SystemExit(f'O modelo mudou: não achei a forma {shape_id}. Atualize tool/homologacao/preencher.py.')
    return achou


def tabela_do(slide):
    for s in slide.shapes:
        if s.has_table:
            return s
    raise SystemExit('O modelo mudou: slide sem tabela.')


# ── imagens ──────────────────────────────────────────────────────────────────
def imagens_de(pasta, prefixo):
    achadas = []
    for ext in ('png', 'jpg', 'jpeg', 'PNG', 'JPG', 'JPEG'):
        achadas += glob.glob(os.path.join(pasta, f'{prefixo}*.{ext}'))
    return sorted(set(achadas))


def normalizar(arq):
    """Regrava a imagem em PNG/JPEG comum: foto de celular vem como MPO e
    deitada (orientação no EXIF), que o PowerPoint não entende."""
    from PIL import ImageOps
    with Image.open(arq) as im:
        foto = (im.format or '').upper() in ('JPEG', 'MPO')
        im = ImageOps.exif_transpose(im)
        buf = io.BytesIO()
        if foto:
            im.convert('RGB').save(buf, 'JPEG', quality=88)
        else:
            im.save(buf, 'PNG')
    buf.seek(0)
    return buf


def encaixar(slide, arquivos, esq, topo, larg, alt, folga=60000):
    """Põe as imagens lado a lado dentro da caixa, sem deformar."""
    postas = []
    if not arquivos:
        return postas
    n = len(arquivos)
    cada = (larg - folga * (n + 1)) // n
    x = esq + folga
    for arq in arquivos:
        arq = normalizar(arq)
        with Image.open(arq) as im:
            w, h = im.size
        arq.seek(0)
        escala = min(cada / w, (alt - 2 * folga) / h)
        pw, ph = int(w * escala), int(h * escala)
        postas.append(slide.shapes.add_picture(arq, Emu(x + (cada - pw) // 2), Emu(topo + (alt - ph) // 2), Emu(pw), Emu(ph)))
        x += cada + folga
    return postas


def na_celula(slide, quadro, linha, arquivos):
    t = quadro.table
    esq = quadro.left + t.columns[0].width
    topo = quadro.top + sum(r.height for r in list(t.rows)[:linha])
    encaixar(slide, arquivos, esq, topo, t.columns[1].width, t.rows[linha].height)


def texto_em_imagem(linhas, destaque=()):
    """"Print" de um arquivo de texto (manifest do APK)."""
    try:
        fonte = ImageFont.truetype('DejaVuSansMono.ttf', 22)
    except OSError:
        aqui = os.path.join(os.path.dirname(__file__), '..', '..', 'assets', 'fonts', 'DejaVuSansMono.ttf')
        fonte = ImageFont.truetype(os.path.abspath(aqui), 22)
    larg = max(int(fonte.getlength(l)) for l in linhas) + 40
    alt = 30 * len(linhas) + 40
    im = Image.new('RGB', (larg, alt), '#1e1e1e')
    d = ImageDraw.Draw(im)
    for i, l in enumerate(linhas):
        cor = '#ffd866' if any(p in l for p in destaque) else '#d4d4d4'
        d.text((20, 20 + 30 * i), l, font=fonte, fill=cor)
    buf = io.BytesIO()
    im.save(buf, 'PNG')
    buf.seek(0)
    return buf


# ── operações ────────────────────────────────────────────────────────────────
def ler_operacoes(pasta):
    arq = os.path.join(pasta, 'operacoes.jsonl')
    ops = []
    if os.path.exists(arq):
        with open(arq, encoding='utf-8') as f:
            for linha in f:
                linha = linha.strip()
                if linha:
                    try:
                        op = json.loads(linha)
                    except ValueError:
                        continue
                    # O PowerShell antigo lia o log do adb na página de código
                    # do console ("N├úo autorizada"): desfaz.
                    for chave, valor in list(op.items()):
                        if isinstance(valor, str) and any(c in valor for c in '├┬Ô'):
                            for pagina in ('cp850', 'cp437'):
                                try:
                                    op[chave] = valor.encode(pagina).decode('utf-8')
                                    break
                                except (UnicodeEncodeError, UnicodeDecodeError):
                                    pass
                    ops.append(op)
    return sorted(ops, key=lambda o: o.get('at', 0))


def quando(op, fuso):
    return datetime.fromtimestamp(op['at'] / 1000, fuso).strftime('%d/%m/%Y %H:%M:%S')


def achar(ops, tipo, centavos, ok):
    """A operação mais recente daquele tipo, valor e resultado."""
    for o in reversed(ops):
        if o.get('op') == 'payment' and o.get('type') == tipo and o.get('amount_cents') == centavos and bool(o.get('ok')) == ok:
            return o
    return None


def achar_estorno(ops, atk):
    for o in reversed(ops):
        if o.get('op') == 'cancel' and o.get('atk') == atk and o.get('ok'):
            return o
    return None


# ── Roteiro de Testes ────────────────────────────────────────────────────────
def preencher_roteiro(modelo, dados, pasta, saida, fuso):
    prs = Presentation(modelo)
    sl = prs.slides
    obs_extra = dados.get('observacoes', {})

    t = tabela_do(sl[2]).table
    campos = [
        ('parceiro', 'Nome do parceiro'), ('produto', 'Nome do produto'), ('versao', 'Versão do produto'),
        ('app_name', 'AppName'), ('terminal', 'Terminal utilizado'), ('stonecode', 'StoneCode de teste'),
    ]
    for i, (chave, rotulo) in enumerate(campos):
        valor = str(dados.get(chave) or '').strip()
        if valor:
            celula(t, i, valor, 10)
        else:
            falta(f'Roteiro, Dados do parceiro: "{rotulo}" (campo "{chave}" do dados.json)')

    urls = [u for u in dados.get('urls', []) if u.strip()]
    if urls:
        celula(tabela_do(sl[3]).table, 0, '\n'.join(urls), 9)
    else:
        falta('Roteiro, URLs externas (campo "urls" do dados.json)')

    # Teste 001 — manifest do APK compilado.
    quadro = tabela_do(sl[4])
    prints = imagens_de(pasta, 'teste-001')
    manifest = os.path.join(pasta, 'manifest.txt')
    if not prints and os.path.exists(manifest):
        with open(manifest, encoding='utf-8', errors='replace') as f:
            linhas = [l.rstrip('\n').replace('http://schemas.android.com/apk/res/android:', 'android:')[:72]
                      for l in f if l.strip()][:14]
        badging = os.path.join(pasta, 'manifest-badging.txt')
        if os.path.exists(badging):
            with open(badging, encoding='utf-8', errors='replace') as f:
                pacote = next((l.strip() for l in f if l.startswith('package:')), '')
            pedacos = [p for p in pacote.replace('package: ', '').split(' ') if p.split('=')[0] in ('name', 'versionCode', 'versionName')]
            linhas = ['$ aapt2 dump badging app-release.apk', 'package: ' + ' '.join(pedacos), '',
                      '$ aapt2 dump xmltree --file AndroidManifest.xml app-release.apk'] + linhas
        prints = [texto_em_imagem(linhas, destaque=('versionName', 'versionCode', 'package'))]
    if prints:
        na_celula(sl[4], quadro, 0, prints)
    else:
        falta('Roteiro, Teste 001: manifest do APK (rode tool\\homologacao.ps1 com o APK compilado)')

    ops = ler_operacoes(pasta)
    DEEPLINK = 'Integração por Deeplink (payment-app).'

    def teste(indice, numero, op, linhas_obs, com_atk=True, rotulo_falta=''):
        slide = sl[indice]
        quadro = tabela_do(slide)
        tab = quadro.table
        ultima = len(tab.rows) - 1
        linha_obs = ultima - 1
        if op is not None:
            celula(tab, 0, quando(op, fuso), 10)
            if com_atk:
                celula(tab, 1, op.get('atk') or '', 10)
        else:
            falta(f'Roteiro, Teste {numero}: {rotulo_falta} não está em operacoes.jsonl')
        obs = obs_extra.get(numero) or (' '.join(linhas_obs) if op is not None else '')
        if obs:
            celula(tab, linha_obs, obs, 7.5)
        fotos = imagens_de(pasta, f'teste-{numero}')
        if fotos:
            na_celula(slide, quadro, ultima, fotos[:3])
        elif op is not None or numero in ('002', '003', '004', '008'):
            falta(f'Roteiro, Teste {numero}: print/foto (arquivo teste-{numero}*.png ou .jpg na pasta de evidências)')

    def negada(o):
        return [DEEPLINK, f'Retorno da Stone: "{o.get("message") or ""}" (code {o.get("code")}).',
                'O Mobiz POS mostra a mensagem recebida e não registra o pagamento.'] if o else []

    def aprovada(o, extra=''):
        if not o:
            return []
        partes = [DEEPLINK, f'Autorização {o.get("authorization_code") or "-"}', f'{o.get("card") or ""}.'.strip()]
        return [p for p in partes if p and p != '.'] + ([extra] if extra else []) + \
            ['Comprovante impresso pelo app de pagamento da Stone.']

    def estorno(o):
        return ['Cancelamento por Deeplink (cancel-app), iniciado no Mobiz POS em Configurações > Maquininha > '
                'Operações da maquininha > Estornar. Comprovante impresso pelo app da Stone.'] if o else []

    o2 = achar(ops, 'CREDIT', 51, False)
    teste(5, '002', o2, negada(o2), com_atk=False, rotulo_falta='crédito negado de R$ 0,51')
    o3 = achar(ops, 'CREDIT', 55, False)
    teste(6, '003', o3, negada(o3), com_atk=False, rotulo_falta='crédito negado de R$ 0,55')
    o4 = achar(ops, 'CREDIT', 500, True)
    teste(7, '004', o4, aprovada(o4), rotulo_falta='crédito aprovado de R$ 5,00')
    o5 = achar_estorno(ops, o4['atk']) if o4 else None
    teste(8, '005', o5, estorno(o5), rotulo_falta='estorno do crédito de R$ 5,00')
    o6 = achar(ops, 'CREDIT', 10000, True)
    parcelas = (o6 or {}).get('installments')
    teste(9, '006', o6, aprovada(o6, 'Parcelamento sem juros em 2x escolhido na tela do app de pagamento da Stone'
                                   + (f' (retorno: {parcelas} parcelas).' if parcelas else '.')),
          rotulo_falta='crédito parcelado aprovado de R$ 100,00')
    o7 = achar_estorno(ops, o6['atk']) if o6 else None
    teste(10, '007', o7, estorno(o7), rotulo_falta='estorno do parcelado de R$ 100,00')
    o8 = achar(ops, 'DEBIT', 8000, True)
    teste(11, '008', o8, aprovada(o8), rotulo_falta='débito aprovado de R$ 80,00')
    o9 = achar_estorno(ops, o8['atk']) if o8 else None
    teste(12, '009', o9, estorno(o9), rotulo_falta='estorno do débito de R$ 80,00')
    o10 = achar(ops, 'PIX', 1500, True)
    teste(13, '010', o10, aprovada(o10), rotulo_falta='Pix aprovado de R$ 15,00')

    destino = os.path.join(saida, 'roteiro-de-testes-preenchido.pptx')
    prs.save(destino)
    return destino


# ── Guia de Ativação ─────────────────────────────────────────────────────────
PASSOS_ACESSO = [
    'Na primeira abertura, informe o endereço da sua loja no Mobizweb (ex.: minhaloja). O app completa com .mobizweb.com.br.',
    'Digite o e-mail e a senha do operador (os mesmos do Mobizweb) e toque em Entrar.',
    'Se o usuário tiver mais de uma loja, escolha a loja em que vai trabalhar.',
    'O mapa de mesas e comandas da loja abre: o acesso está pronto.',
    'Ainda não tem loja ou usuário? Fale com o suporte Mobiz (contatos no topo).',
]
PASSOS_ATIVACAO = [
    'Abra o caixa: aba Caixa, informe o valor inicial e toque em Abrir caixa.',
    'Em Mais > Configurações > Maquininha, deixe ligado "Cobrar cartão e Pix na maquininha".',
    'Pronto! Na mesa, toque em Receber conta: cartão e Pix são cobrados na maquininha.',
]


def trocar_por_imagem(slide, alvo, arquivo):
    """Põe a imagem no lugar da forma (mesma caixa, sem deformar) e a remove."""
    for nova in encaixar(slide, [arquivo], alvo.left, alvo.top, alvo.width, alvo.height, folga=0):
        # Mesma camada da forma trocada: o que estava por cima (número do
        # passo, moldura) continua por cima.
        alvo._element.addprevious(nova._element)
    alvo._element.getparent().remove(alvo._element)


def preencher_guia(modelo, dados, pasta, saida):
    prs = Presentation(modelo)
    # Só o template fica: capa, instruções e exemplos saem (pedido da Stone).
    lista = prs.slides._sldIdLst
    for item in list(lista)[:-1]:
        prs.part.drop_rel(item.rId)
        lista.remove(item)
    s = prs.slides[0]
    app = dados.get('app_name') or 'Mobiz POS'
    sup = dados.get('suporte', {})

    etiqueta = forma(s, 110)  # "TEMPLATE"
    etiqueta._element.getparent().remove(etiqueta._element)

    logo = dados.get('logo')
    if logo and os.path.exists(logo):
        trocar_por_imagem(s, forma(s, 107), logo)
    else:
        por_texto(forma(s, 107).text_frame, dados.get('parceiro') or app, negrito=True)
        falta('Guia: logo do parceiro (campo "logo" do dados.json com o caminho de um PNG)')

    terminais = dados.get('terminais')
    if terminais:
        por_texto(forma(s, 82).text_frame, ['Terminais Suportados', terminais])
    else:
        falta('Guia: modelos de terminal suportados (campo "terminais")')

    def contato(chave, rotulo):
        v = str(sup.get(chave) or '').strip()
        if not v:
            falta(f'Guia: {rotulo} (campo "suporte.{chave}")')
        return v or 'XPTO'

    por_texto(forma(s, 85).text_frame, ['Dúvidas? Suporte Parceiro:', 'Capitais e regiões', 'metropolitanas:',
                                        contato('capitais', 'telefone para capitais e regiões metropolitanas')])
    por_texto(forma(s, 103).text_frame, ['Demais localidades:', contato('demais', 'telefone para demais localidades')])
    rodape = [str(sup.get(k) or '').strip() for k in ('horario', 'site')]
    if not rodape[0]:
        falta('Guia: horário de atendimento (campo "suporte.horario") — a linha foi omitida')
    por_texto(forma(s, 104).text_frame, [r for r in rodape if r] or [''])

    por_texto(forma(s, 87).text_frame, f'1. Localizando o App {app}')
    por_texto(forma(s, 93).text_frame, f'Localize o App “{app}”')

    # Telas da Stone (menu e ícone do app): só troca se foram colhidas no terminal.
    menu, icone = imagens_de(pasta, 'guia-1'), imagens_de(pasta, 'guia-2')
    if menu and icone:
        for sid in (99, 100):  # molduras vermelhas do exemplo
            m = forma(s, sid)
            m._element.getparent().remove(m._element)
        trocar_por_imagem(s, forma(s, 60), menu[0])
        trocar_por_imagem(s, forma(s, 61), icone[0])
    else:
        falta('Guia, seção 1: telas do menu da Stone com o ícone do app (guia-1*.png e guia-2*.png) — ficaram as do modelo')

    por_texto(forma(s, 124).text_frame,
              f'Para acessar o {app} é preciso ter uma loja ativa no Mobizweb e um usuário (garçom ou caixa). '
              'Siga as orientações abaixo:')
    for sid, texto in zip((118, 120, 122, 126, 128), PASSOS_ACESSO):
        por_texto(forma(s, sid).text_frame, texto)
    for sid, texto in zip((81, 78, 80), PASSOS_ATIVACAO):
        por_texto(forma(s, sid).text_frame, texto)

    # Telas: 2 caixas largas na seção 2 e 4 caixas em pé na seção 3.
    def tela(sid, prefixos, onde, descer=0, crescer=0):
        arquivos = next((imagens_de(pasta, p)[:1] for p in prefixos if imagens_de(pasta, p)), [])
        alvo = forma(s, sid)
        if arquivos:
            encaixar(s, arquivos, alvo.left, alvo.top + descer, alvo.width, alvo.height + crescer, folga=20000)
            alvo._element.getparent().remove(alvo._element)
        else:
            falta(f'Guia, {onde}: tela {" / ".join(prefixos)}*.png')

    # Seção 2: as caixas do modelo são largas; a tela em pé usa a folga abaixo.
    tela(111, ['guia-3'], 'seção 2 (login)', crescer=300000)
    tela(114, ['guia-4'], 'seção 2 (mapa de mesas)', crescer=220000)
    # Seção 3: as telas descem um pouco para o texto dos passos não cobri-las.
    tela(71, ['guia-5'], 'seção 3 (abrir o caixa)', descer=420000)
    tela(62, ['guia-6'], 'seção 3 (configuração da maquininha)', descer=420000)
    tela(65, ['guia-7'], 'seção 3 (receber conta)', descer=420000)
    tela(68, ['guia-8', 'teste-004'], 'seção 3 (pagamento aprovado)', descer=420000)

    destino = os.path.join(saida, 'guia-de-ativacao-preenchido.pptx')
    prs.save(destino)
    return destino


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--roteiro', help='modelo do Roteiro de Testes (.pptx)')
    ap.add_argument('--guia', help='modelo do Guia de Ativação (.pptx)')
    ap.add_argument('--dados', required=True, help='dados.json (ver dados.exemplo.json)')
    ap.add_argument('--evidencias', required=True, help='pasta colhida por tool/homologacao.ps1')
    ap.add_argument('--saida', default='.', help='pasta dos arquivos preenchidos')
    ap.add_argument('--fuso', type=float, default=-3, help='horas em relação a UTC para as datas (Brasília = -3)')
    a = ap.parse_args()
    with open(a.dados, encoding='utf-8') as f:
        dados = json.load(f)
    os.makedirs(a.saida, exist_ok=True)
    fuso = timezone(timedelta(hours=a.fuso))
    if a.roteiro:
        print('Roteiro:', preencher_roteiro(a.roteiro, dados, a.evidencias, a.saida, fuso))
    if a.guia:
        print('Guia:   ', preencher_guia(a.guia, dados, a.evidencias, a.saida))
    if FALTAS:
        print(f'\nFicou em branco ({len(FALTAS)}):')
        for f_ in FALTAS:
            print('  -', f_)
    return 0


if __name__ == '__main__':
    sys.exit(main())
