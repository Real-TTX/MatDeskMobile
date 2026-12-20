# QuickDesk für iPhone, iPad (und später Android)

QuickDesk ist das Programm, mit dem ein Kunde seinen Bildschirm für seinen Support freigibt, ohne etwas einzurichten. Auf dem PC ist es eine einzelne Datei, auf dem
Handy diese App. Sie zeigt eine **ID** und ein **Kennwort**, fragt vor jedem Zugriff (Standard: Ablehnen) und zeigt einen roten Balken, solange jemand zusieht.
**Auf iPhone und iPad kann der Support nur ansehen, nicht bedienen**; iOS lässt keine App eine andere steuern.

Teil von **MatDesk**, der Fernwartung wie TeamViewer:

| Variante | Repo |
|---|---|
| Server (desk.matcloud.info) | [Real-TTX/MatDesk](https://github.com/Real-TTX/MatDesk) |
| Kern: Desk-API v1, Server-Bibliothek, Agent | [Real-TTX/MatGate](https://github.com/Real-TTX/MatGate) |
| MatDesk-App + QuickDesk für Windows und macOS | [Real-TTX/MatDeskDesktop](https://github.com/Real-TTX/MatDeskDesktop) |
| **QuickDesk für iOS (und Android)** | dieses Repo |

- `ios/`: SwiftUI-App (iOS 17+, iPhone und iPad) mit einer Broadcast Upload Extension (ReplayKit). Das Swift-Paket `ios/Packages/DeskHost` spricht die Desk-API v1 als Host.
- `android/`: zweiter Schritt.
- `docs/CONCEPT.md`: was geht und was nicht, wie App und Extension zusammenspielen, was dem Kern fehlte. `docs/HOST-WIRE.md`: der Draht im Einzelnen.

Gebaut wird auf dem Mac mini (`ios/scripts/mac.sh`) und in GitHub Actions (`.github/workflows/ios.yml`).
