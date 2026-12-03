# OBS Virtual Mic — безопасная лаборатория Hyper-V (Windows 11 Pro)

Цель: проверить в отдельной гостевой Windows, загружается ли экспериментальный драйвер и появляется ли устройство записи Microphone (OBS Virtual Mic), не устанавливая .sys на основной компьютер.

## Основной ПК не переводим в тестовый режим

- НИКОГДА не выполняйте bcdedit /set testsigning on, импорт тестового сертификата в доверенные корни и установку экспериментального драйвера на ОСНОВНОМ ПК.
- scripts/New-VirtualMic-HyperVLab.ps1 по умолчанию ничего не изменяет; только ключ -Create создаёт новую ВМ, не меняя Secure Boot/HVCI/BCD физического компьютера.
- Гостевая ВМ изолирована от сети по умолчанию. Она может аварийно перезагружаться без падения основного Windows (но Hyper-V занимает ресурсы компьютера).
- Тестовая загрузка драйвера не означает, что он готов к установке в обычной Windows с Secure Boot/HVCI и подписью Microsoft.

## Этап 1 — бесплатная проверка хоста (без администратора)

1. Скачайте https://github.com/exveasy/obszoomer/raw/refs/heads/main/scripts/New-VirtualMic-HyperVLab.ps1 в Downloads.
2. Выполните в PowerShell:

    powershell -NoProfile -ExecutionPolicy Bypass -NoExit -File "$HOME\Downloads\New-VirtualMic-HyperVLab.ps1"

3. Проверьте вывод, особенно Hyper-V PowerShell tools, виртуализацию CPU и доступные RAM/диск.

Если Hyper-V отсутствует: Windows 11 Pro включает Hyper-V, но его может потребоваться активировать через Компоненты Windows → Hyper-V с последующей перезагрузкой. Включение Hyper-V изменяет конфигурацию основной ОС и может влиять на некоторые приложения — это отдельный осознанный шаг, скрипт не включает Hyper-V сам.

## Этап 2 — создать гостевую Windows (явное согласие -Create)

1. Загрузите Windows 11 ISO с официального сайта: https://www.microsoft.com/software-download/windows11
2. Запустите PowerShell от имени администратора.
3. Укажите реальный путь к скачанному ISO и каталог для ВМ. Пример с диском E:

    powershell -NoProfile -ExecutionPolicy Bypass -NoExit -File "$HOME\Downloads\New-VirtualMic-HyperVLab.ps1" -IsoPath "E:\ISO\Win11.iso" -VmDirectory "E:\HyperV\OBS-VirtualMic-Lab" -Create

4. Скрипт создаёт OBS-VirtualMic-Lab: Generation 2, 4 GB RAM, два виртуальных CPU, динамический VHDX до 80 GB, виртуальный TPM и Secure Boot внутри VM. Никакой драйвер в гостя не устанавливается.
5. Откройте Диспетчер Hyper-V → OBS-VirtualMic-Lab → Подключиться → Пуск и установите Windows в VM.
6. После настройки гостя сначала сохраните чистую контрольную точку:

    Checkpoint-VM -Name "OBS-VirtualMic-Lab" -SnapshotName "Clean Windows (before driver tests)"

Для работы Windows 11 VM необходима законная лицензия или подходящая оценочная редакция Windows.

Если установщик Windows 11 потребует интернет для первоначальной настройки, подключите только VM к доступному виртуальному коммутатору на основном ПК (PowerShell администратора):

    Get-VMSwitch
    if (-not (Get-VMNetworkAdapter -VMName "OBS-VirtualMic-Lab")) { Add-VMNetworkAdapter -VMName "OBS-VirtualMic-Lab" }
    Connect-VMNetworkAdapter -VMName "OBS-VirtualMic-Lab" -SwitchName "Default Switch"

Если Default Switch отсутствует, используйте имя подходящего коммутатора из Get-VMSwitch или настройте сеть через Диспетчер Hyper-V. После завершения настройки ОС и загрузки нужного ПО **отключите сеть VM до испытаний экспериментального драйвера**:

    Disconnect-VMNetworkAdapter -VMName "OBS-VirtualMic-Lab"

Эти команды управляют сетью ВИРТУАЛЬНОЙ МАШИНЫ, но не создают общий доступ к папкам основного ПК. Не открывайте гостю доступ к приватным данным.

## Этап 3 — безопасно перенести файлы в гостя

На основном ПК уже есть каталог с локально подписанной копией:

    $HOME\Documents\OBS-VirtualMic-Local-Test

В нём должны быть obs-virtual-mic.cat, obs-virtual-mic.sys, obs-virtual-mic.inf.

Экспортируйте ТОЛЬКО открытый сертификат (приватный ключ не передавать) на основном ПК:

    $thumb = 'D7B9F6173670B6B8FAD97D371FDAFAA6165AFE4F'
    Export-Certificate -Cert (Get-Item "Cert:\CurrentUser\My\$thumb") -FilePath "$HOME\Documents\OBS-VirtualMic-Local-Test\obs-virtual-mic-test.cer"

В Hyper-V включите Guest Service Interface для этой VM. Это позволяет копировать отдельные файлы без сети, в гостевую Windows (гость должен быть запущен):

    Enable-VMIntegrationService -VMName "OBS-VirtualMic-Lab" -Name "Guest Service Interface"
    $src = "$HOME\Documents\OBS-VirtualMic-Local-Test"
    foreach ($n in @("obs-virtual-mic.cat","obs-virtual-mic.sys","obs-virtual-mic.inf","obs-virtual-mic-test.cer")) {
        Copy-VMFile -Name "OBS-VirtualMic-Lab" -SourcePath (Join-Path $src $n) -DestinationPath "C:\VM-Lab\$n" -FileSource Host -CreateFullPath
    }

Не используйте старый OBS-плагин после усиления прав IOCTL: нужен актуальный DLL из успешной Actions-сборки https://github.com/exveasy/obszoomer/actions/runs/47041826925. Его нужно отдельно перенести в гостевую OBS. Актуальный пакет драйвера: https://github.com/exveasy/obszoomer/actions/runs/47041968370

## Этап 4 — только после настройки изолированной VM

Прежде чем разрешать тестовую загрузку, убедитесь по диагностике, что команды запущены ВНУТРИ гостевой Windows. Гостевой тест может потребовать отдельного режима TESTSIGNING и отключения Secure Boot исключительно ВИРТУАЛЬНОЙ МАШИНЫ, а также импорта открытого сертификата в доверенные LocalMachine\Root и TrustedPublisher гостевой Windows.

Это штатный путь тестирования, описанный Microsoft: https://learn.microsoft.com/en-us/windows-hardware/drivers/install/the-testsigning-boot-configuration-option

НЕ выполняйте эти операции на хосте. На госте перед изменением Secure Boot проверьте шифрование устройства/BitLocker и сохраните ключ восстановления, если оно включено. Сделайте контрольную точку VM.

Для перехода к тестовой загрузке в отдельной VM:

1. Завершите работу гостевой Windows, а на хосте отключите Secure Boot ТОЛЬКО для OBS-VirtualMic-Lab:

    Set-VMFirmware -VMName "OBS-VirtualMic-Lab" -EnableSecureBoot Off

2. Запустите гостя. ТОЛЬКО в PowerShell гостя с правами администратора:

    bcdedit /set testsigning on
    Import-Certificate -FilePath "C:\VM-Lab\obs-virtual-mic-test.cer" -CertStoreLocation Cert:\LocalMachine\Root
    Import-Certificate -FilePath "C:\VM-Lab\obs-virtual-mic-test.cer" -CertStoreLocation Cert:\LocalMachine\TrustedPublisher
    Restart-Computer

3. После перезагрузки в госте запустите ТОЛЬКО диагностику:

    powershell -NoProfile -ExecutionPolicy Bypass -File "C:\VM-Lab\Check-VirtualMic-HyperVGuest.ps1" -DriverFolder "C:\VM-Lab"

Скрипт: https://github.com/exveasy/obszoomer/blob/main/scripts/Check-VirtualMic-HyperVGuest.ps1 — проверяет производителя/модель VM и отказывается запускаться на физическом хосте. Его нужно предварительно скопировать в VM.

4. ТОЛЬКО после проверки статуса подписи, доверия и тестового режима можно экспериментально создать Root\OBSVirtualMic и установить INF внутри VM. Команда pnputil /add-driver /install одна обычно не создаёт новый root-enumerated device node; Microsoft документирует devgen /add /bus ROOT /hardwareid Root\OBSVirtualMic + pnputil /add-driver ... /install или DevCon для тестовых устройств: https://learn.microsoft.com/en-us/windows-hardware/drivers/devtest/devcon-migration

Тестовая подпись .cat может оказаться недостаточной для загрузки .sys с некоторыми политиками Code Integrity/HVCI: в этом случае сначала анализируйте точную ошибку, а не ослабляйте защиту основного компьютера.

## Что будем проверять после установки в госте

- Устройство ROOT\OBSVIRTUALMIC появляется без ошибки в диспетчере устройств.
- В Get-PnpDevice -Class AudioEndpoint появляется Microphone (OBS Virtual Mic).
- OBS в госте видит драйвер и может передать тестовый звуковой сигнал.
- Гостевая VM не падает при CONNECT, DISCONNECT, остановке OBS, перезапуске.
- Журналы событий Windows / код ошибки устройства помогают локализовать дефекты, если не работает.

При BSOD гостевой Windows откатитесь на созданную контрольную точку; основной ПК остаётся без экспериментального драйвера.

## Ограничения

До подписанного Microsoft релизного драйвера и независимых тестов совместимости/безопасности пакет нельзя устанавливать на обычную защищённую Windows. Тест в гостевой Windows — это инженерная проверка, не замена официальной подписи.
