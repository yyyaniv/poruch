# «Поруч»: код POC iPhone ← Mac

Нативні клієнти для iPhone і Mac, сімейний API, авторизовані медіасеанси та окремий технічний стенд.

- [Запуск і конфігурація](docs/RUNBOOK.md)
- [Архітектура](docs/ARCHITECTURE.md)
- [Ліцензії](docs/THIRD_PARTY_NOTICES.md)

Швидкий старт: `bash poc/demo.sh` ([деталі](docs/RUNBOOK.md#mvp-швидкий-старт)).

## Компоненти

`apple/` — targets PoruchRecipient та PoruchHelper, SwiftUI, ScreenCaptureKit, WebRTC. `packages/PoruchCore/` — типізовані протоколи, захист станів і TLS pinning. `backend/` — TypeScript, PostgreSQL, HTTPS/WSS, довіра, запити, сеанси, APNs-провайдер. `stand/` — окремий одноразовий двосторонній стенд. `infra/` — шаблони PostgreSQL і TURN.

## Автоматичні перевірки

Команди виконуються з кореня репозиторію:

```sh
npm --prefix poc/stand ci --ignore-scripts
npm --prefix poc/backend ci --ignore-scripts
npm --prefix poc/backend run typecheck
npm --prefix poc/backend test
npm --prefix poc/stand test
swift test --package-path poc/packages/PoruchCore
```

Інтеграційні тести використовують PostgreSQL-движок PGlite у пам'яті й перевіряють SQL, транзакції та HTTP/WSS.

Для компіляції потрібні Xcode із SDK iOS 27+, macOS SDK та XcodeGen. `project.yml` — джерело конфігурації Xcode-проєкту. WebRTC зафіксований на версії 154.0.0; SPM перевіряє checksum бінарного артефакту.
