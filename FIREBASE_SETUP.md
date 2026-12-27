# Connecting Live 2-Phone Real-Time Chat (Firebase)

The app compiles and installs immediately in local preview mode. Once your APK builds cleanly on GitHub Actions, follow these steps to connect live messaging between two phones:

1. **Create a Firebase project:** Go to [Firebase Console](https://console.firebase.google.com/) and create a free project.
2. **Add an Android app:** Use package name `com.example.dayplanner` (must match the GitHub Actions workflow).
3. **Download `google-services.json`:** Place it at `android/app/google-services.json` in your GitHub repo.
4. **Enable Firebase services:**
   - **Authentication:** Enable Anonymous or Email/Password sign-in.
   - **Cloud Firestore:** Create database in test mode, then apply the rules below.
5. **Add packages to `pubspec.yaml`:**
   ```yaml
   firebase_core: ^3.6.0
   firebase_auth: ^5.3.1
   cloud_firestore: ^5.4.4
   firebase_storage: ^12.3.2
   ```
6. **Firestore rules (`firestore.rules`):**
   ```javascript
   rules_version = '2';
   service cloud.firestore {
     match /databases/{database}/documents {
       match /chats/{chatId} {
         allow read, write: if request.auth != null && request.auth.uid in resource.data.participants;
         allow create: if request.auth != null && request.auth.uid in request.resource.data.participants;
         match /messages/{msgId} {
           allow read, write: if request.auth != null &&
             request.auth.uid in get(/databases/$(database)/documents/chats/$(chatId)).data.participants;
         }
       }
     }
   }
   ```
7. Push to `main` on GitHub to automatically rebuild your updated `app-release.apk`.
