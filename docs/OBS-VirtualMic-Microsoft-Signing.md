# OBS Virtual Mic — подготовка к официальной подписи Microsoft

**Статус:** экспериментальный драйвер ядра Windows. Ни GitHub Actions, ни этот документ не делают его пригодным для установки на основной ПК.

## Что создаёт наш GitHub Actions

Workflow `.github/workflows/obs-virtual-mic-driver-check.yml` собирает драйвер из закреплённого upstream-коммита, применяет временные исправления к clone, запускает проверку статических проблем, InfVerif и Inf2Cat и подготавливает:

- `obs-virtual-mic-unsigned-driver-VM-ONLY.zip` — архив для просмотра, а не установщик.
- `obs-virtual-mic-attestation-UNSIGNED-NOT-FOR-INSTALL` — артефакт с CAB `obs-virtual-mic-attestation-UNSIGNED.cab`. Он содержит `OBSVirtualMic/obs-virtual-mic.sys`, `.inf`, `.cat` и `.pdb`.

CAB собирается Windows `makecab.exe`; `expand.exe` проверяет состав и SHA-256-хеши. **CAB неподписанный, автоматически не отправляется и не публикуется для установки.**

Официальный формат CAB и порядок отправки:
https://learn.microsoft.com/en-us/windows-hardware/drivers/dashboard/code-signing-attestation

## Что должен выполнить уполномоченный издатель

1. Зарегистрировать организацию в **Microsoft Windows Hardware Developer Program / Partner Center** и привязать действующий **EV code-signing certificate** (обязателен для регистрации и attestation). Рекомендуется проверять текущие правила в Microsoft Learn.
2. Перед отправкой завершить инженерную проверку безопасности драйвера и протестировать его на изолированной тестовой Windows (в том числе с HVCI и Driver Verifier). Сборка, InfVerif и Inf2Cat **не заменяют** эти тесты.
3. С официальными ключами, хранящимися в аппаратном токене/HSM, подписать **CAB** подходящим зарегистрированным сертификатом через `signtool` согласно процедуре удостоверяющего центра. Пример команды, которую должен адаптировать администратор сертификата (не выполнять, если сертификата нет):

   ```powershell
   signtool sign /sha1 <CERT_THUMBPRINT> /fd SHA256 /tr https://timestamp.digicert.com /td SHA256 /v obs-virtual-mic-attestation-UNSIGNED.cab
   ```

4. Загрузить подписанный CAB в **Partner Center → Hardware** и запросить соответствующую подпись Windows для заявленных ОС. Автоматическую загрузку через GitHub с секретами EV-ключа не настраивать.
5. После одобрения скачать **выданный Microsoft** пакет и проверить цифровую подпись и цепочку доверия `signtool verify /pa /v <file>`; проверить каталог. Microsoft может заменить исходный `.cat` своей подписью.
6. Только после независимого тестирования и успешной проверки подписи разработать процедуру установки и удаления устройства `Root\OBSVirtualMic` и тест реальной записи из OBS. Не отключать Secure Boot, HVCI и контроль подписи.

## Важные ограничения

- Microsoft подтверждает: для attestation Hardware Dashboard нужен учётный профиль организации с EV-сертификатом. GitHub не может выдать подпись Microsoft.
- Attestation signatures для розничных драйверов имеют ограничения публикации через Windows Update — смотреть актуальные условия Microsoft.
- `Driver Not Found` в OBS ожидается, пока корректно подписанный драйвер не установлен.
- Аудит CI сообщает о **проблемах, требующих проверки**, в том числе времени жизни KS pin и параллельных IOCTL. **Зелёный CI — не разрешение на установку.**
- Новая DLL должна соответствовать драйверу по идентификаторам IOCTL. Старая DLL, установленная в OBS до изменения кода, не использует усиленные права доступа.
- Не загружайте личные EV-ключи, PFX, пароли или токены в публичные GitHub Actions и artifacts.

## Документация Microsoft

- Attestation signing: https://learn.microsoft.com/en-us/windows-hardware/drivers/dashboard/code-signing-attestation
- Code signing requirements: https://learn.microsoft.com/en-us/windows-hardware/drivers/dashboard/code-signing-reqs
- Driver signing offerings: https://learn.microsoft.com/en-us/windows-hardware/drivers/dashboard/driver-signing-offerings
- Security of IOCTLs: https://learn.microsoft.com/en-us/windows-hardware/drivers/kernel/defining-i-o-control-codes
