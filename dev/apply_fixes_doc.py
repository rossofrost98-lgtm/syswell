#!/usr/bin/env python3
"""Исправления по документу «изменения syswell»: быстрая проверка, удаление программ в Pro,
замер скорости, «Чистый реестр», проценты 0-100 у всех задач.

python3 apply_fixes_doc.py "<папка для разработчиков>"
Повторный запуск безопасен: уже встроенное пропускается.
"""
import json, os, re, sys

ROOT = sys.argv[1]
SRC = os.path.join(ROOT, 'src')


def rd(p):
    return open(p, encoding='utf-8-sig').read().replace('\r\n', '\n')


def wr(p, t):
    with open(p, 'w', encoding='utf-8-sig', newline='') as f:
        f.write(t.replace('\n', '\r\n'))


def patch(name, edits):
    p = os.path.join(SRC, name)
    t = rd(p)
    for key, anchor, new, mode in edits:
        if key in t:
            continue
        if anchor not in t:
            sys.exit('НЕ НАЙДЕНО место вставки в %s: %r' % (name, anchor[:90]))
        if t.count(anchor) != 1:
            sys.exit('Место вставки встречается не один раз в %s: %r' % (name, anchor[:90]))
        if mode == 'before':
            t = t.replace(anchor, new + anchor, 1)
        elif mode == 'after':
            t = t.replace(anchor, anchor + new, 1)
        else:
            t = t.replace(anchor, new, 1)
    wr(p, t)
    print('ok', name)


# ======================= 6. Проценты 0-100 у любой задачи =======================
PROG_FN = r"""# Ход задачи 0-100 %. Настоящие проценты (от утилит, шагов или строк «Прогресс: N%») главнее;
# пока их нет, полоса растёт по оценке времени действия. Значение никогда не уменьшается.
function Set-JobProg([int]$pc, [bool]$real) {
    $j = $script:Job; if ($null -eq $j) { return }
    if ($real) { $j.RealProg = $true }
    if ($pc -lt 0) { $pc = 0 }; if ($pc -gt 100) { $pc = 100 }
    if ($pc -lt [int]$j.ProgVal) { return }
    $j.ProgVal = $pc
    $ui = $script:UI
    $ui.Prog.IsIndeterminate = $false; $ui.Prog.Value = $pc
    $ui.TbProg.Text = ([string]$pc + ' %'); $ui.TbProg.Visibility = 'Visible'
}
# Сколько секунд обычно идёт задача: из описания действия («10-30 сек», «1-3 мин»), иначе по числу шагов.
function Get-JobEstSec([string]$id, [int]$steps) {
    $sec = 0
    try {
        $a = $script:Actions | Where-Object { $_.Id -eq $id } | Select-Object -First 1
        if ($a -and [string]$a.Time -match '(\d+)\s*(?:-\s*(\d+))?\s*(сек|мин|ч)') {
            $n = [double]$Matches[1]; if ($Matches[2]) { $n = [double]$Matches[2] }
            $sec = switch ($Matches[3]) { 'мин' { $n * 60 } 'ч' { $n * 3600 } default { $n } }
        }
    } catch {}
    if ($sec -le 0) { $sec = 20 * [math]::Max(1, $steps) }
    return [math]::Max(5, $sec)
}
"""

patch('62_ui_core.ps1', [
    ('function Set-JobProg', 'function Tick-Job {', PROG_FN, 'before'),
    ("'@@PROG'    { Set-JobProg",
     "'@@PROG'    { $pc = [int]$p[1]; $script:UI.Prog.IsIndeterminate = $false; $script:UI.Prog.Value = $pc; $script:UI.TbProg.Text = ([string]$pc + ' %'); $script:UI.TbProg.Visibility = 'Visible' }",
     "'@@PROG'    { Set-JobProg ([int]$p[1]) $true }", 'replace'),
    ("Прогресс|Скорость|Ход):", "    [void]$j.Text.AppendLine($s)\n    Append-Log $s\n}",
     "    if ($s -match '(?:Прогресс|Скорость|Ход):\\s*(\\d{1,3})\\s*%') { Set-JobProg ([int]$Matches[1]) $true }\n", 'before'),
    ('if (-not $j.RealProg -and $j.Est -and',
     "        while ($n -lt 500 -and $j.Queue.TryDequeue([ref]$line)) { $n++; Process-Line $line }\n",
     "        if (-not $j.RealProg -and $j.Est -and -not $j.Done) {\n"
     "            $el = ((Get-Date) - $j.Start).TotalSeconds\n"
     "            Set-JobProg ([int](95 * (1 - [math]::Exp(-1.6 * $el / $j.Est)))) $false\n"
     "        }\n", 'after'),
    ('Est = (Get-JobEstSec', "        IsDryRun = ($IsDryRun -or [bool]$ui.ChkDryRun.IsChecked)\n    }\n",
     "    $script:Job.Start = Get-Date; $script:Job.ProgVal = 0; $script:Job.RealProg = $false\n"
     "    $script:Job.Est = (Get-JobEstSec $ActionId @($Steps).Count)\n", 'after'),
    ("$ui.TbProg.Text = '0 %'",
     "    $ui.Prog.IsIndeterminate = $true\n    $ui.Prog.Value = 0\n    $ui.TbProg.Visibility = 'Collapsed'\n    Start-WebAnim $Title",
     "    $ui.Prog.IsIndeterminate = $false\n    $ui.Prog.Value = 0\n    $ui.TbProg.Text = '0 %'; $ui.TbProg.Visibility = 'Visible'\n    Start-WebAnim $Title", 'replace'),
])

# ======================= 1. Быстрая проверка: исправления должны помогать =======================
# Службы BITS, Центр обновления и Установщик запускаются по требованию и сами останавливаются:
# это норма, а не проблема. Замечание - только про службы, которые должны работать всегда.
patch('40_worker.ps1', [
    ("-notin 'BITS', 'wuauserv', 'msiserver'",
     "elseif ($s.StartMode -eq 'Auto' -and $s.State -ne 'Running') { $warn += $crit[$s.Name] }",
     "elseif ($s.StartMode -eq 'Auto' -and $s.State -ne 'Running' -and $s.Name -notin 'BITS', 'wuauserv', 'msiserver') { $warn += $crit[$s.Name] }", 'replace'),
])
patch('30_actions.ps1', [
    ("foreach ($n in 'RpcSs', 'Winmgmt', 'EventLog', 'Dnscache', 'CryptSvc', 'Spooler')",
     "        'Готово. Если службы снова становятся Disabled",
     "        # Службы, которые должны работать всегда: если тип запуска «Автоматически», а служба стоит - запускаем.\n"
     "        foreach ($n in 'RpcSs', 'Winmgmt', 'EventLog', 'Dnscache', 'CryptSvc', 'Spooler') {\n"
     "            $s2 = Get-CimInstance Win32_Service -Filter (\"Name='\" + $n + \"'\") -ErrorAction SilentlyContinue\n"
     "            if ($s2 -and $s2.StartMode -eq 'Auto' -and $s2.State -ne 'Running') {\n"
     "                try { Start-Service -Name $n -ErrorAction Stop; $n + ': запущена' } catch { $n + ': не удалось запустить - ' + $_.Exception.Message }\n"
     "            }\n"
     "        }\n", 'before'),
])

FIXABLE = r"""# Проблемы, которые «Исправить всё» умеет исправлять сама (по ним потом считается «исправлено N из M»).
function Get-FixableProblems {
    $ids = @(Get-FixAllIds)
    return @(@($script:dtChecks.Select("Level='bad' OR Level='warn'")) | Where-Object {
        $a = [string]$_['ActionId']; if ($a -eq 'ui:clean') { $a = 'temp-clean' }
        $a -and $ids -contains $a
    } | ForEach-Object { [string]$_['Title'] })
}
"""
patch('64_ui_tools.ps1', [
    ("if ($a -eq 'ui:clean') { $a = 'temp-clean' }\n        if (-not ($script:Actions",
     "        if (-not ($script:Actions | Where-Object { $_.Id -eq $a })) { continue }\n        if (-not $ids.Contains($a)) { [void]$ids.Add($a) }",
     "        if ($a -eq 'ui:clean') { $a = 'temp-clean' }\n        if (-not ($script:Actions | Where-Object { $_.Id -eq $a })) { continue }\n        if (-not $ids.Contains($a)) { [void]$ids.Add($a) }", 'replace'),
    ('function Get-FixableProblems', 'function Update-Score {', FIXABLE, 'before'),
    ('$script:FixBefore = @(Get-FixableProblems)', '    $script:FixBefore = @(Get-CheckProblems)\n    $started = (Start-WorkJob -Title \'Исправить всё\'',
     "    $script:FixBefore = @(Get-FixableProblems)\n    $started = (Start-WorkJob -Title 'Исправить всё'", 'replace'),
])
# Итог: если места всё ещё мало, говорим, что делать дальше.
p = os.path.join(SRC, '62_ui_core.ps1'); t = rd(p)
if 'места всё ещё мало' not in t:
    m = re.search(r"(?m)^        Show-Verdict 'warn' \$txt \(\(T 'Что можно сделать[^\n]*\n", t)
    if not m:
        sys.exit('НЕ НАЙДЕНО: итог «Проверено повторно»')
    add = ("        if (@($left | Where-Object { $_ -like 'Свободное место*' }).Count) {\n"
           "            $script:UI.TbHints.Text = (T 'Временные файлы удалены, но места всё ещё мало: нажмите «Очистить диск» и удалите большие файлы или ненужные программы.') + \"`r`n\" + $script:UI.TbHints.Text\n"
           "            $script:UI.TbHints.Visibility = 'Visible'\n"
           "        }\n")
    t = t[:m.end()] + add + t[m.end():]
    wr(p, t); print('ok 62_ui_core.ps1 (итог про место)')

# ======================= 3. Замер скорости: несколько серверов и проценты =======================
p = os.path.join(SRC, '40_worker.ps1'); t = rd(p)
if 'proof.ovh.net' not in t:
    a = "        Emit 'Измеряю скорость скачивания (около 10 секунд)...'\n"
    b = "        } catch { Mark 'warn' ('Скорость измерить не удалось: ' + $_.Exception.Message) }\n"
    i = t.find(a); k = t.find(b, i)
    if i < 0 or k < 0:
        sys.exit('НЕ НАЙДЕНО: замер скорости в Invoke-SpeedTest')
    new = (a +
           "        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072\n"
           "        # Cloudflare отвечает 403 на запрос без «браузерного» заголовка, поэтому есть User-Agent и запасные серверы.\n"
           "        $urls = @('https://speed.cloudflare.com/__down?bytes=100000000', 'https://proof.ovh.net/files/100Mb.dat', 'http://speedtest.tele2.net/100MB.zip')\n"
           "        $lastErr = ''\n"
           "        foreach ($u in $urls) {\n"
           "            $resp = $null; $st = $null\n"
           "            try {\n"
           "                $req = [System.Net.HttpWebRequest]::Create($u); $req.Timeout = 15000; $req.ReadWriteTimeout = 15000\n"
           "                $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Supernova'\n"
           "                $resp = $req.GetResponse(); $st = $resp.GetResponseStream()\n"
           "                $buf = New-Object byte[] 65536; $tot = 0; $lastPct = -1; $sw = [System.Diagnostics.Stopwatch]::StartNew()\n"
           "                while ($sw.Elapsed.TotalSeconds -lt 10) {\n"
           "                    $n = $st.Read($buf, 0, $buf.Length); if ($n -le 0) { break }; $tot += $n\n"
           "                    $pct = [int][math]::Min(100, $sw.Elapsed.TotalSeconds * 10)\n"
           "                    if ($pct -ge $lastPct + 10) { $lastPct = $pct; Emit ('Скорость: ' + $pct + '%') }\n"
           "                }\n"
           "                $sec = $sw.Elapsed.TotalSeconds\n"
           "                if ($sec -gt 0.5 -and $tot -gt 0) { $mbps = [math]::Round($tot * 8 / $sec / 1e6, 1); Emit 'Скорость: 100%'; break }\n"
           "            } catch { $lastErr = $_.Exception.Message }\n"
           "            finally { if ($st) { $st.Close() }; if ($resp) { $resp.Close() } }\n"
           "        }\n"
           "        if ($mbps -lt 0) { Mark 'warn' ('Скорость измерить не удалось (все серверы недоступны): ' + $lastErr) }\n")
    t = t[:i] + new + t[k + len(b):]
    wr(p, t); print('ok 40_worker.ps1 (скорость)')

# ======================= 5. Чистый реестр =======================
CLEAN_REG = r"""Add-Action 'clean-registry' $gClean 'Чистый реестр (с откатом)' 'Находит в реестре записи уже удалённых программ (их деинсталлятора и папки нет на диске) и удаляет их. Перед этим сохраняет копию на Рабочий стол: двойной щелчок по .reg файлу вернёт всё обратно.' $true 'medium' '10-40 сек' @(
    (S-Ps (SB {
        $roots = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
        if (-not $IsAdmin) { $roots = @($roots[2]); 'Нет прав администратора: проверяю только записи текущего пользователя.' }
        $bad = @(); $all = @()
        foreach ($r in $roots) { $all += @(Get-ChildItem $r -ErrorAction SilentlyContinue | ForEach-Object { @{ K = $_; R = $r } }) }
        $i = 0
        foreach ($x in $all) {
            $i++
            if ($i % 25 -eq 0) { 'Прогресс: ' + [int](50 * $i / [math]::Max(1, $all.Count)) + '%' }
            $p = Get-ItemProperty $x.K.PSPath -ErrorAction SilentlyContinue
            $u = [string]$p.UninstallString
            if (-not $p.DisplayName -or -not $u -or $u -match '(?i)msiexec') { continue }
            $exe = if ($u -match '^\s*"([^"]+)"') { $Matches[1] } else { ($u -split '\s+(?=/|-)')[0].Trim() }
            if ($exe -and $exe -match '^[A-Za-z]:\\' -and -not (Test-Path -LiteralPath $exe)) {
                $loc = [string]$p.InstallLocation
                if (-not $loc -or -not (Test-Path -LiteralPath $loc)) { $bad += [pscustomobject]@{ Path = $x.K.PSPath; Name = [string]$p.DisplayName; Key = $x.K.Name } }
            }
        }
        'Прогресс: 50%'
        'Проверено записей: ' + $all.Count + '. Записей удалённых программ найдено: ' + $bad.Count
        if ($bad.Count -eq 0) { 'Прогресс: 100%'; 'Реестр в порядке, удалять нечего.'; return }
        $bk = Join-Path ([Environment]::GetFolderPath('Desktop')) ('Supernova_реестр_копия_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.reg')
        $lines = New-Object System.Collections.Generic.List[string]; $lines.Add('Windows Registry Editor Version 5.00')
        $n = 0
        foreach ($b in $bad) {
            $n++; $f = Join-Path $env:TEMP ('syswell_reg_' + $n + '.reg')
            & reg.exe export $b.Key $f /y 2>&1 | Out-Null
            if (-not (Test-Path -LiteralPath $f)) { 'Не удалось сохранить копию записи «' + $b.Name + '» - очистку отменяю, ничего не удалено.'; return }
            foreach ($l in @(Get-Content -LiteralPath $f -Encoding Unicode | Select-Object -Skip 1)) { $lines.Add($l) }
            Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
        }
        [IO.File]::WriteAllLines($bk, $lines, [Text.Encoding]::Unicode)
        'Копия для отката: ' + $bk
        $k = 0
        foreach ($b in $bad) {
            $k++
            Remove-Item -LiteralPath $b.Path -Recurse -Force -ErrorAction SilentlyContinue
            'Прогресс: ' + (50 + [int](50 * $k / $bad.Count)) + '% - удалена запись: ' + $b.Name
        }
        'Готово. Удалено записей: ' + $bad.Count + '. Вернуть всё: двойной щелчок по файлу копии на Рабочем столе.'
    })) )
"""
patch('30_actions.ps1', [
    ("Add-Action 'clean-registry'", "Add-Action 'icon-cache'", CLEAN_REG, 'before'),
])

# ======================= 2. Удаление программ в Pro =======================
patch('50_ui.xaml', [
    ('x:Name="BtnListReg"',
     '                  <Button x:Name="BtnListUpg" Style="{StaticResource BtnBase}" Content="Показать доступные обновления"/>\n',
     '                  <Button x:Name="BtnListReg" Style="{StaticResource BtnBase}" Content="Все программы (для удаления)" ToolTip="Полный список программ, как в «Приложения» Windows, включая те, которых нет в winget"/>\n', 'after'),
])
REG_LIST = r"""# Полный список установленных программ из реестра (как в «Приложения» Windows): для удаления без winget.
$script:RegUninst = @{}
function Show-RegApps {
    $script:RegUninst = @{}
    $script:dtInst.Rows.Clear()
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $apps = @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and -not $_.SystemComponent -and -not $_.ParentKeyName -and ($_.QuietUninstallString -or $_.UninstallString) } | Sort-Object DisplayName -Unique)
    foreach ($a in $apps) {
        $cmd = if ($a.QuietUninstallString) { [string]$a.QuietUninstallString } else { [string]$a.UninstallString }
        $cmd = $cmd -replace '(?i)msiexec(\.exe)?\s+/I', 'msiexec.exe /X'
        $id = 'reg:' + $a.PSChildName
        $script:RegUninst[$id] = $cmd
        $row = $script:dtInst.NewRow()
        $row['Sel'] = $false; $row['Name'] = [string]$a.DisplayName; $row['Id'] = $id
        $row['Version'] = [string]$a.DisplayVersion; $row['Available'] = ''; $row['Source'] = 'Windows'
        [void]$script:dtInst.Rows.Add($row)
    }
    Show-Verdict 'info' ((T 'Найдено программ:') + ' ' + $apps.Count + '. ' + (T 'Отметьте ненужные галочками и нажмите «Удалить отмеченные».')) ''
}
$script:UI.BtnListReg.Add_Click({ Show-RegApps })
# Из меню «Программы»: открыть список всех программ для удаления.
function Open-Uninstall {
    Set-NavTo 'Winget'
    try { $script:UI.TabWg.SelectedIndex = 2 } catch {}
    Show-RegApps
}
"""
patch('63_ui_tabs.ps1', [
    ('function Show-RegApps', '$script:UI.BtnUninstSel.Add_Click({', REG_LIST, 'before'),
    ("$id.StartsWith('reg:')",
     "$script:UI.BtnUninstSel.Add_Click({\n    if (-not (Need-Winget)) { return }\n    $sel = Get-CheckedRows $script:dtInst $script:UI.GridInst\n    if ($sel.Count -eq 0) { Show-Msg 'Отметьте программы галочками.'; return }\n    $names = ($sel | ForEach-Object { [string]$_['Name'] }) -join \"`r`n\"\n    $steps = @()\n    foreach ($r in $sel) {\n",
     "$script:UI.BtnUninstSel.Add_Click({\n    $sel = Get-CheckedRows $script:dtInst $script:UI.GridInst\n    if ($sel.Count -eq 0) { Show-Msg 'Отметьте программы галочками.'; return }\n    if (@($sel | Where-Object { -not ([string]$_['Id']).StartsWith('reg:') }).Count -gt 0 -and -not (Need-Winget)) { return }\n    $names = ($sel | ForEach-Object { [string]$_['Name'] }) -join \"`r`n\"\n    $steps = @()\n    foreach ($r in $sel) {\n        $id = [string]$r['Id']\n        if ($id.StartsWith('reg:')) { $steps += (S-Exe 'cmd.exe' @('/c', [string]$script:RegUninst[$id]) 'oem'); continue }\n", 'replace'),
])
patch('69z_ui_groups.ps1', [
    ("Open-Uninstall",
     "        @{ Label = 'Обновить программы'; Sub = 'обновить всё установленное'; Act = { Invoke-TileClick $script:UI.BtnSimpleUpdateApps } }\n",
     "        @{ Label = 'Удалить программы'; Sub = 'список всех программ, отметить и удалить'; Act = { Open-Uninstall } }\n"
     "        @{ Label = 'Чистый реестр'; Sub = 'убрать записи уже удалённых программ, с копией'; Act = { Invoke-FixAction 'clean-registry' } }\n", 'after'),
])

# ======================= переводы =======================
lp = os.path.join(SRC, 'data', 'lang.json')
lj = json.load(open(lp, encoding='utf-8-sig'))
add = {
    'en': {
        'Все программы (для удаления)': 'All programs (to uninstall)',
        'Найдено программ:': 'Programs found:',
        'Отметьте ненужные галочками и нажмите «Удалить отмеченные».': 'Tick the ones you do not need and press «Uninstall selected».',
        'Удалить программы': 'Uninstall programs',
        'список всех программ, отметить и удалить': 'full list of programs, tick and uninstall',
        'Чистый реестр': 'Clean registry',
        'убрать записи уже удалённых программ, с копией': 'remove leftovers of uninstalled programs, with a backup',
        'Временные файлы удалены, но места всё ещё мало: нажмите «Очистить диск» и удалите большие файлы или ненужные программы.':
            'Temporary files were deleted, but space is still low: press «Clean disk» and remove large files or unneeded programs.',
    },
    'kk': {
        'Все программы (для удаления)': 'Барлық бағдарламалар (жою үшін)',
        'Найдено программ:': 'Табылған бағдарламалар:',
        'Отметьте ненужные галочками и нажмите «Удалить отмеченные».': 'Керек емесін белгілеп, «Белгіленгендерді жою» батырмасын басыңыз.',
        'Удалить программы': 'Бағдарламаларды жою',
        'список всех программ, отметить и удалить': 'барлық бағдарламалар тізімі, белгілеп жою',
        'Чистый реестр': 'Тізілімді тазалау',
        'убрать записи уже удалённых программ, с копией': 'жойылған бағдарламалардың жазбаларын көшірмемен алып тастау',
        'Временные файлы удалены, но места всё ещё мало: нажмите «Очистить диск» и удалите большие файлы или ненужные программы.':
            'Уақытша файлдар жойылды, бірақ орын әлі де аз: «Дискіні тазалау» батырмасын басып, үлкен файлдарды немесе керек емес бағдарламаларды жойыңыз.',
    },
    'actions_en': {'clean-registry': ['Clean registry (with rollback)', 'Removes registry entries of programs that are already uninstalled (their uninstaller and folder are gone). A .reg backup is saved to the Desktop first: double-click it to restore everything.']},
    'actions_kk': {'clean-registry': ['Тізілімді тазалау (кері қайтарумен)', 'Жойылып кеткен бағдарламалардың тізілімдегі жазбаларын жояды. Алдымен жұмыс үстеліне .reg көшірмесі сақталады: бәрін қайтару үшін оны екі рет басыңыз.']},
}
for lg, d in add.items():
    for k, v in d.items():
        lj[lg].setdefault(k, v)
with open(lp, 'w', encoding='utf-8', newline='') as f:
    json.dump(lj, f, ensure_ascii=False, indent=1)
print('ok lang.json')
