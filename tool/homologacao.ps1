<#
.SYNOPSIS
  Colhe, pela USB, as evidências da homologação da Stone: telas do app em cada
  teste do Roteiro de Testes, as operações (data, valor, ATK) e o manifest do APK.

.DESCRIPTION
  O script NÃO passa o cartão por você: ele diz o que fazer na maquininha e,
  quando você aperta Enter, fotografa a tela dela e guarda com o nome do teste.
  As cobranças e estornos o app anota sozinho (Configurações > Maquininha >
  Operações da maquininha); o script lê essas anotações pelo log do Android.

  Antes: instale o app na maquininha de desenvolvimento (.\tool\maquininha.ps1),
  entre na loja de testes, abra o caixa e deixe uma mesa aberta com R$ 200,00
  ou mais em itens — todos os testes são pagamentos parciais dessa mesa.

  Resultado: a pasta homologacao\evidencias e o arquivo homologacao\evidencias.zip
  (fora do git). Fotos tiradas com o celular (comprovante em papel) podem ser
  copiadas para a mesma pasta com o nome do teste, ex.: teste-005-foto.jpg.

.EXAMPLE
  .\tool\homologacao.ps1                    # roteiro completo
  .\tool\homologacao.ps1 -Passo teste-004   # refaz só um passo
  .\tool\homologacao.ps1 -SoColher          # só lê operações e manifest e gera o zip
#>
[CmdletBinding()]
param(
    # Refaz só o passo com este nome (ex.: teste-004, guia-2-login).
    [string]$Passo,
    # Não pede telas: só lê as operações, o manifest do APK e gera o zip.
    [switch]$SoColher,
    # Pula as telas do Guia de Ativação.
    [switch]$SemGuia,
    # APK que será enviado à Stone (para o Teste 001).
    [string]$Apk
)

$ErrorActionPreference = 'Stop'
# O adb escreve em UTF-8; sem isto os acentos do log chegam trocados ("N├úo").
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$Projeto = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Pacote  = 'br.com.mobizweb.pos'
$Saida   = Join-Path $Projeto 'homologacao\evidencias'
$Zip     = Join-Path $Projeto 'homologacao\evidencias.zip'
if (-not $Apk) { $Apk = Join-Path $Projeto 'build\app\outputs\flutter-apk\app-release.apk' }

function Passo-Titulo($texto) { Write-Host "`n==> $texto" -ForegroundColor Cyan }
function Info($texto)  { Write-Host "    $texto" }
function Aviso($texto) { Write-Host "    $texto" -ForegroundColor Yellow }
function Falha($texto) { Write-Host "`nERRO: $texto" -ForegroundColor Red; exit 1 }

# Roda um programa externo sem que o stderr vire exceção (PowerShell 5.1).
function Rodar {
    param([string]$Programa, [string[]]$Argumentos)
    $anterior = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $saida = & $Programa @Argumentos 2>&1 | ForEach-Object { "$_" }
        $script:Codigo = $LASTEXITCODE
        return $saida
    } finally { $ErrorActionPreference = $anterior }
}

function Somar-Path($pasta) {
    if ($pasta -and (Test-Path $pasta) -and (($env:Path -split [IO.Path]::PathSeparator) -notcontains $pasta)) {
        $env:Path = "$pasta$([IO.Path]::PathSeparator)$env:Path"
    }
}

function Gravar($arquivo, $linhas) {
    [IO.File]::WriteAllLines((Join-Path $Saida $arquivo), [string[]]@($linhas), (New-Object Text.UTF8Encoding($false)))
}

# ── Ambiente e maquininha ───────────────────────────────────────────────────
if (-not $env:ANDROID_HOME -and (Test-Path 'C:\dev\android-sdk')) { $env:ANDROID_HOME = 'C:\dev\android-sdk' }
if ($env:ANDROID_HOME) { Somar-Path (Join-Path $env:ANDROID_HOME 'platform-tools') }
if (-not (Get-Command adb -ErrorAction SilentlyContinue)) { Falha 'adb não encontrado. Rode antes .\tool\setup-windows.ps1.' }

New-Item -ItemType Directory -Force -Path $Saida | Out-Null

[void](Rodar 'adb' @('start-server'))
$aparelhos = @(Rodar 'adb' @('devices') | Where-Object { $_ -match "`tdevice\s*$" })
if ($aparelhos.Count -ne 1) { Falha "Esperava 1 maquininha ligada por USB; o adb vê $($aparelhos.Count)." }
$Serial = ($aparelhos[0] -split "`t")[0]

# "NoAparelho" e não "Adb": o PowerShell não diferencia maiúsculas, e uma função
# chamada Adb seria chamada no lugar do adb.exe (recursão sem fim).
function NoAparelho([string[]]$Argumentos) { return Rodar 'adb' (@('-s', $Serial) + $Argumentos) }
function Prop($nome) { return ((NoAparelho @('shell', 'getprop', $nome)) -join '').Trim() }

$fabricante = Prop 'ro.product.manufacturer'
$modelo     = Prop 'ro.product.model'
$android    = Prop 'ro.build.version.release'
Passo-Titulo "Maquininha: $fabricante $modelo (Android $android)"
$versaoApp = ((NoAparelho @('shell', 'dumpsys', 'package', $Pacote)) | Where-Object { $_ -match 'versionName=' } | Select-Object -First 1)
if (-not $versaoApp) { Falha "O app $Pacote não está instalado na maquininha. Rode .\tool\maquininha.ps1." }
Info "App instalado: $(("$versaoApp").Trim())"
Gravar 'terminal.txt' @(
    "fabricante=$fabricante", "modelo=$modelo", "android=$android",
    "app=$(("$versaoApp").Trim())", "colhido_em=$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
)

# ── Operações anotadas pelo app (linhas MOBIZ_STONE {json} no log) ──────────
$ArquivoOps = Join-Path $Saida 'operacoes.jsonl'
$Operacoes = New-Object 'System.Collections.Generic.List[string]'
if (Test-Path $ArquivoOps) { foreach ($l in [IO.File]::ReadAllLines($ArquivoOps)) { if ($l.Trim()) { $Operacoes.Add($l.Trim()) } } }

function Colher-Operacoes {
    $novas = 0
    foreach ($linha in (NoAparelho @('logcat', '-d', '-v', 'raw', '-s', 'flutter:I'))) {
        $i = $linha.IndexOf('MOBIZ_STONE {')
        if ($i -lt 0) { continue }
        $json = $linha.Substring($i + 12).Trim()
        if (-not $Operacoes.Contains($json)) { $Operacoes.Add($json); $novas++ }
    }
    [IO.File]::WriteAllLines($ArquivoOps, $Operacoes.ToArray(), (New-Object Text.UTF8Encoding($false)))
    return $novas
}

function Mostrar-Ultima {
    if ($Operacoes.Count -eq 0) { return }
    try {
        $o = $Operacoes[$Operacoes.Count - 1] | ConvertFrom-Json
        $quando = ([DateTimeOffset]::FromUnixTimeMilliseconds([long]$o.at)).LocalDateTime.ToString('dd/MM/yyyy HH:mm:ss')
        $valor = ('{0:N2}' -f ([double]$o.amount_cents / 100))
        $res = if ($o.ok) { 'APROVADA' } else { "NÃO APROVADA ($($o.message))" }
        Info "Última operação lida: $($o.op) $($o.type) R$ $valor - $res - $quando - ATK $($o.atk)"
    } catch { }
}

# ── Foto da tela ────────────────────────────────────────────────────────────
function Fotografar($nome) {
    $remoto = '/sdcard/mobiz-homologacao.png'
    $local = Join-Path $Saida "$nome.png"
    [void](NoAparelho @('shell', 'screencap', '-p', $remoto))
    [void](NoAparelho @('pull', $remoto, $local))
    [void](NoAparelho @('shell', 'rm', '-f', $remoto))
    if ((Test-Path $local) -and ((Get-Item $local).Length -gt 0)) { Info "Tela salva: $nome.png"; return $true }
    Aviso 'Não consegui fotografar a tela (alguns apps da Stone bloqueiam a captura). Tire uma foto com o celular'
    Aviso "e salve em $Saida com o nome $nome.jpg."
    return $false
}

# ── Roteiro ─────────────────────────────────────────────────────────────────
$Roteiro = @(
    @{ id = 'guia-1-menu-stone'; grupo = 'guia'; titulo = 'Guia de Ativação: tela inicial da Stone'
       fazer = 'Saia do Mobiz POS e deixe na tela inicial da maquininha Stone (onde fica o botão do Menu).' },
    @{ id = 'guia-2-icone-app'; grupo = 'guia'; titulo = 'Guia de Ativação: ícone do app'
       fazer = 'Abra o Menu da Stone e deixe visível o ícone do Mobiz POS.' },
    @{ id = 'guia-3-login'; grupo = 'guia'; titulo = 'Guia de Ativação: login'
       fazer = 'Abra o Mobiz POS. Se estiver logado, saia (Mais > Sair). Preencha o endereço da loja e o e-mail (sem a senha).' },
    @{ id = 'guia-4-mesas'; grupo = 'guia'; titulo = 'Guia de Ativação: app aberto'
       fazer = 'Entre com a senha e deixe no mapa de mesas.' },
    @{ id = 'guia-5-caixa'; grupo = 'guia'; titulo = 'Guia de Ativação: abrir o caixa'
       fazer = 'Toque na aba Caixa e deixe na tela de abertura do caixa (ou do caixa aberto).' },
    @{ id = 'guia-6-maquininha'; grupo = 'guia'; titulo = 'Guia de Ativação: configuração da maquininha'
       fazer = 'Mais > Configurações e role até a seção Maquininha ("Apps da Stone encontrados" e "Cobrar cartão e Pix na maquininha").' },
    @{ id = 'guia-7-receber'; grupo = 'guia'; titulo = 'Guia de Ativação: receber conta'
       fazer = 'Abra a mesa de testes (R$ 200,00 ou mais em itens) e toque em Receber conta. Deixe a tela com as formas de pagamento.' },

    @{ id = 'teste-002'; grupo = 'teste'; titulo = 'Teste 002 - Crédito à vista negado (R$ 0,51)'
       fazer = 'Em Receber conta, escolha Crédito, valor 0,51, cobre e passe o cartão (à vista). Quando VOLTAR ao Mobiz POS com o aviso vermelho de não aprovada na tela, aperte Enter.' },
    @{ id = 'teste-003'; grupo = 'teste'; titulo = 'Teste 003 - Crédito à vista negado (R$ 0,55)'
       fazer = 'Mesma mesa: Crédito, valor 0,55, à vista. Com o aviso vermelho na tela do Mobiz POS, aperte Enter.' },
    @{ id = 'teste-004'; grupo = 'teste'; titulo = 'Teste 004 - Crédito à vista aprovado (R$ 5,00)'
       fazer = 'Mesma mesa: Crédito, valor 5,00, à vista. Deve aprovar e imprimir o comprovante. Com o Mobiz POS mostrando o valor recebido, aperte Enter. Guarde o comprovante.' },
    @{ id = 'teste-005'; grupo = 'teste'; titulo = 'Teste 005 - Cancelamento do crédito de R$ 5,00'
       fazer = 'Mais > Configurações > Maquininha > Operações da maquininha. Na cobrança de R$ 5,00 toque em Estornar e conclua na tela da Stone. De volta à lista (APROVADA - ESTORNADA), aperte Enter. Guarde o comprovante.' },
    @{ id = 'teste-006'; grupo = 'teste'; titulo = 'Teste 006 - Crédito parcelado em 2x sem juros (R$ 100,00)'
       fazer = 'Mesma mesa: Crédito, valor 100,00. Na tela da Stone escolha PARCELADO SEM JUROS (lojista), 2 vezes. Com o Mobiz POS mostrando o valor recebido, aperte Enter.' },
    @{ id = 'teste-007'; grupo = 'teste'; titulo = 'Teste 007 - Cancelamento do parcelado de R$ 100,00'
       fazer = 'Operações da maquininha: Estornar a cobrança de R$ 100,00. De volta à lista, aperte Enter.' },
    @{ id = 'teste-008'; grupo = 'teste'; titulo = 'Teste 008 - Débito aprovado (R$ 80,00)'
       fazer = 'Mesma mesa: Débito, valor 80,00. Com o Mobiz POS mostrando o valor recebido, aperte Enter.' },
    @{ id = 'teste-009'; grupo = 'teste'; titulo = 'Teste 009 - Cancelamento do débito de R$ 80,00'
       fazer = 'Operações da maquininha: Estornar a cobrança de R$ 80,00. De volta à lista, aperte Enter.' },
    @{ id = 'teste-010'; grupo = 'teste'; titulo = 'Teste 010 - Pix aprovado (R$ 15,00)'
       fazer = 'Mesma mesa: Pix da maquininha (não o Pix online), valor 15,00. Pague o QR. Com o Mobiz POS mostrando o valor recebido, aperte Enter. Se a loja não tiver Pix na maquininha, pule (P).' },
    @{ id = 'operacoes'; grupo = 'teste'; titulo = 'Lista final das operações'
       fazer = 'Abra Mais > Configurações > Maquininha > Operações da maquininha e deixe a lista no topo.' }
)

if (-not $SoColher) {
    $lista = $Roteiro
    if ($SemGuia) { $lista = @($lista | Where-Object { $_.grupo -ne 'guia' }) }
    if ($Passo)   {
        $lista = @($Roteiro | Where-Object { $_.id -eq $Passo })
        if ($lista.Count -eq 0) { Falha "Passo '$Passo' não existe. Passos: $(($Roteiro | ForEach-Object { $_.id }) -join ', ')" }
    }

    Write-Host "`nEm cada passo: faça o que está escrito NA MAQUININHA e volte aqui." -ForegroundColor Green
    Write-Host 'Enter = fotografar a tela   |   P = pular o passo   |   S = sair (o que já foi colhido fica salvo)' -ForegroundColor Green

    :passos foreach ($p in $lista) {
        Passo-Titulo $p.titulo
        Info $p.fazer
        $n = 1
        while ($true) {
            $pergunta = if ($n -eq 1) { '    [Enter] fotografar / [P] pular / [S] sair' } else { '    [Enter] próximo passo / [M] mais uma foto deste passo' }
            $r = (Read-Host $pergunta).Trim().ToUpper()
            if ($n -eq 1) {
                if ($r -eq 'S') { break passos }
                if ($r -eq 'P') { Info 'Pulado.'; break }
            } elseif ($r -ne 'M') { break }
            $nome = if ($n -eq 1) { $p.id } else { "$($p.id)-$n" }
            [void](Fotografar $nome)
            if ($p.grupo -eq 'teste') {
                $novas = Colher-Operacoes
                if ($novas -gt 0) { Mostrar-Ultima } elseif ($p.id -ne 'operacoes') { Aviso 'Nenhuma operação nova no log. Confira se a cobrança chegou a voltar para o Mobiz POS.' }
            }
            $n++
        }
    }
}

# ── Colheita final ──────────────────────────────────────────────────────────
Passo-Titulo 'Operações anotadas pelo app'
[void](Colher-Operacoes)
Info "$($Operacoes.Count) operação(ões) em operacoes.jsonl"
if ($Operacoes.Count -eq 0) {
    Aviso 'Nenhuma. O log do Android é apagado quando a maquininha reinicia: nesse caso use a foto da lista'
    Aviso '"Operações da maquininha" (passo operacoes), que tem as mesmas informações.'
}

Passo-Titulo 'Teste 001 - manifest do APK compilado'
$aapt = $null
if ($env:ANDROID_HOME) {
    $aapt = Get-ChildItem (Join-Path $env:ANDROID_HOME 'build-tools') -Recurse -Filter 'aapt2.exe' -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1
}
if (-not (Test-Path $Apk)) {
    Aviso "APK não encontrado em $Apk. Compile (.\tool\build.ps1) ou informe -Apk <arquivo>."
} elseif (-not $aapt) {
    Aviso 'aapt2 não encontrado no Android SDK (build-tools).'
} else {
    $xml = Rodar $aapt.FullName @('dump', 'xmltree', '--file', 'AndroidManifest.xml', $Apk)
    $badging = Rodar $aapt.FullName @('dump', 'badging', $Apk)
    Gravar 'manifest.txt' $xml
    Gravar 'manifest-badging.txt' $badging
    $mb = [math]::Round((Get-Item $Apk).Length / 1MB, 1)
    Gravar 'apk.txt' @("arquivo=$(Split-Path $Apk -Leaf)", "tamanho_mb=$mb", "sha256=$((Get-FileHash $Apk -Algorithm SHA256).Hash)")
    Info (($badging | Where-Object { $_ -match '^package:' } | Select-Object -First 1))
    Info "APK de $mb MB. O Version Name e o Version Code acima devem ser os mesmos do formulário do Partner Hub."
}

Passo-Titulo 'Pacote das evidências'
if (Test-Path $Zip) { Remove-Item $Zip -Force }
Compress-Archive -Path (Join-Path $Saida '*') -DestinationPath $Zip
Info "Pasta: $Saida"
Info "Zip:   $Zip"
Write-Host "`nPronto. Confira as fotos na pasta, acrescente as do comprovante em papel se quiser" -ForegroundColor Green
Write-Host 'e envie o zip para preencher o Roteiro de Testes e o Guia de Ativação.' -ForegroundColor Green
