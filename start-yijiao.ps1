param([switch]$NoBrowser)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$project = $PSScriptRoot
$cache = Join-Path $project '.yijiao-runtime'
$nodeFolder = 'node-v24.22.3-win-x64'
$engineName = 'katago-v1.18.1-eigenavx2-windows-x64'

function Get-Sha256($File) {
    $stream = [IO.File]::OpenRead($File)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '')
    } finally {
        $stream.Dispose()
        $sha.Dispose()
    }
}

function Save-Download($Name, [string[]]$Urls, $Hash, $File, $Bytes) {
    if ((Test-Path -LiteralPath $File -PathType Leaf) -and (Get-Item -LiteralPath $File).Length -ge $Bytes) {
        if ((Get-Sha256 $File) -eq $Hash) { return }
        Remove-Item -LiteralPath $File
    }
    $curl = Get-Command curl.exe -CommandType Application -ErrorAction SilentlyContinue
    foreach ($url in $Urls) {
        try {
            Write-Host "正在下载 $Name，请保留此窗口……"
            if ($curl) {
                & $curl.Source --fail --location --silent --show-error --connect-timeout 12 --max-time 150 `
                    --speed-limit 1024 --speed-time 20 --continue-at - --output $File $url
                if ($LASTEXITCODE -ne 0) { throw "下载中断（curl $LASTEXITCODE）。" }
            } else {
                Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $File -TimeoutSec 150
            }
            if ((Get-Sha256 $File) -ne $Hash) {
                Remove-Item -LiteralPath $File
                throw '下载文件校验失败。'
            }
            return
        } catch {
            $lastError = $_.Exception.Message
        }
    }
    throw "$Name 下载失败。请检查网络后重新双击启动。$lastError"
}

function Install-Archive($Name, [string[]]$Urls, $Hash, $Destination, $Entry, $Executable, $Bytes) {
    $stage = Join-Path $cache ([Guid]::NewGuid().ToString('N'))
    $zip = "$Destination.zip"
    New-Item -ItemType Directory -Path $stage | Out-Null
    try {
        $content = Join-Path $stage 'content'
        Save-Download $Name $Urls $Hash $zip $Bytes
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        if ($Entry -eq '.') {
            [IO.Compression.ZipFile]::ExtractToDirectory($zip, $content)
        } else {
            New-Item -ItemType Directory -Path $content | Out-Null
            $archive = [IO.Compression.ZipFile]::OpenRead($zip)
            try {
                foreach ($file in @($Executable, 'LICENSE')) {
                    $member = $archive.GetEntry("$Entry/$file")
                    [IO.Compression.ZipFileExtensions]::ExtractToFile($member, (Join-Path $content $file))
                }
            } finally { $archive.Dispose() }
        }
        if (-not (Test-Path -LiteralPath (Join-Path $content $Executable) -PathType Leaf)) {
            throw "$Name 压缩包中缺少 $Executable。"
        }
        [IO.Directory]::Move($content, $Destination)
        Remove-Item -LiteralPath $zip
    } finally {
        $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
        if ($resolvedStage.StartsWith("$cache\", [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath $resolvedStage -Recurse -Force
        }
    }
}

try {
    if (-not [Environment]::Is64BitOperatingSystem) {
        throw '自动准备 AI 需要 64 位 Windows。'
    }
    New-Item -ItemType Directory -Path $cache -Force | Out-Null
    $cache = (Resolve-Path -LiteralPath $cache).Path
    $lock = [IO.File]::Open((Join-Path $cache 'setup.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $installedNode = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        $node = Join-Path $cache "$nodeFolder\node.exe"
        $version = if ($installedNode) { & $installedNode.Source --version }
        if ($version -match '^v(\d+)\.' -and [int]$Matches[1] -ge 22) {
            $node = $installedNode.Source
        } elseif (-not (Test-Path -LiteralPath $node -PathType Leaf)) {
            Install-Archive 'Node.js' @(
                "https://nodejs.org/dist/v24.22.3/$nodeFolder.zip",
                "https://registry.npmmirror.com/-/binary/node/v24.22.3/$nodeFolder.zip"
            ) 'e612af99f626ab415ea225af6bce5c971feb448cb5cae250bb1c3fa50c5f7d9f' (Join-Path $cache $nodeFolder) $nodeFolder 'node.exe' 37762649
        }

        $engine = Join-Path $project 'katago\katago.exe'
        if (-not (Test-Path -LiteralPath $engine -PathType Leaf)) {
            $engine = Join-Path $cache "$engineName\katago.exe"
            if (-not (Test-Path -LiteralPath $engine -PathType Leaf)) {
                Install-Archive 'KataGo' "https://github.com/lightvector/KataGo/releases/download/v1.18.1/$engineName.zip" `
                    '0d62ffa41ee04dd89dd1b80fe45e306c837231cb1e2dccb4f5780d0ca7c313db' (Join-Path $cache $engineName) '.' 'katago.exe' 5899607
            }
        }

        $model = @('katago\model.bin.gz', 'katago\model.txt.gz') | ForEach-Object { Join-Path $project $_ } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
        if (-not $model) {
            $model = Join-Path $cache 'model.txt.gz'
            if (-not (Test-Path -LiteralPath $model -PathType Leaf)) {
                $partial = "$model.part"
                Save-Download 'g170 模型' @(
                    'https://huggingface.co/salty-flower/weiqi-models/resolve/4e432c4280c6a447c264084f825ee512e91a21e3/payload/kata1-b6c96.txt.gz',
                    'https://media.katagotraining.org/uploaded/networks/models/kata1/kata1-b6c96-s175395328-d26788732.txt.gz'
                ) '48d6754de3c4754f95bf6a5ca40957a49e5e915aaaeede133a17b9ccf8fa5fcb' $partial 4967720
                Move-Item -LiteralPath $partial -Destination $model
            }
        }
    } finally {
        $lock.Dispose()
    }

    & $engine version | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw 'KataGo 无法启动。下载的版本需要支持 AVX2 的 x64 Windows 电脑。'
    }
    $env:YIJIAO_OPEN_BROWSER = if ($NoBrowser) { '0' } else { '1' }
    & $node (Join-Path $project 'server.mjs') $engine $model
    exit $LASTEXITCODE
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host '仍可用浏览器打开 index.html 摆棋和查谱。'
    exit 1
}
