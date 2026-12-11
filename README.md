# MobileOdoo iOS App

## Build
This repo uses XcodeGen.

1. Install XcodeGen
2. Generate the project:

```
xcodegen generate
```

3. Open `MobileOdoo.xcodeproj` in Xcode.

## Run
- Set the development team in the project settings.
- The app signs in to the Homestead Gristmill production server (`EnvironmentConfig.productionURL`, database `homestead-gristmill`), so staff only enter a username and password. To test against another server, hold the "Homestead Gristmill" title on the login screen for two seconds to show the server and database fields.
- If multiple companies are returned, select the active company when prompted.

## Finding daily work
- Home shows shortcuts based on the staff member’s available apps. Tap a shipping or production alert to see matching orders. Clear the filters to return to the full list.
- Search Apps for a task such as “receive,” “label,” or “stock.” The account button on Home opens Settings.
- For a packing checklist, confirm each product only after packing the full quantity. Scan the same label again to finish the box.

## Notes
- Push requires a valid APNS key and bundle identifier that matches the app.
- Camera permissions are declared in `MobileApp/Info.plist`.
- Run `MobileOdooUITests` on a Debug simulator. The navigation tests supply sample responses through `WORKSPACE_FIXTURES`, with a local URL protocol that refuses unrecognized requests and writes. The sign-in test never submits credentials.
