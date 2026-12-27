# Lumetto for iPhone

SwiftUI app for iOS 26 and later. It shares `API`, `Features`, `Models`, `SmartCapture`, `Store` and `Theme` with the Mac app in `../macos`, so changes to those six files affect both.

## Install on your phone

1. Install Xcode from the Mac App Store.
2. Open `ios/Lumetto.xcodeproj`.
3. Under the Lumetto target, Signing & Capabilities, choose your Apple ID as the team.
4. Plug in the iPhone, turn on Developer Mode when iOS asks, pick the phone at the top of Xcode and press Run.

With a free Apple ID the app stops opening after 7 days until you run it again.

## Share sheet

`LumettoShare` adds "Lumetto" to the share sheet: a web page, link or selected text becomes a reminder or a Trello card. Reminders are saved on the phone. A card shared with no connection is left in the App Group's `share-inbox/` for the app to send. If Lumetto isn't in the row of apps, tap More at the end of it and turn it on.
