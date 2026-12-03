# Material Ordering System (Supabase + Firebase push)

MH Production orders materials. MH Staging and MH Centralize each pick and deliver the items of their own area.
An admin oversees everything. Data lives in Supabase. Alerts reach closed apps through Firebase.
The APK is built for free by GitHub. You do NOT need Android Studio.

## Folder
- www/index.html                    the app
- supabase/schema.sql               tables, security rules, functions
- supabase/push.sql                 push notification tables and trigger
- supabase/functions/notify/index.ts   the function that sends the alerts
- .github/workflows/build-apk.yml   builds the APK on GitHub
- release.keystore                  fixed signing key, so new APKs install over old ones
- package.json, capacitor.config.json

## 1. Supabase
1. SQL Editor: run supabase/schema.sql, then supabase/push.sql.
2. Authentication > Providers > Email: turn OFF "Confirm email".
3. Table Editor: add rows to materials (part_number, description, type, unit, remark, area) and lines.
4. Admin: register in the app as "Admin", then run:  update profiles set role = 'admin' where lower(name) = 'admin';

## 2. Firebase
1. console.firebase.google.com > your project > add an Android app. Pick any package name you like (for example com.mh.materialordering).
   The build reads the package name from the file, so just keep google-services.json and the app together.
2. Download google-services.json.
3. Project settings > Service accounts > Generate new private key. Keep that file private. It goes into Supabase only (step 4).

## 3. Build the APK on GitHub
1. Create a free account at github.com, then New repository (Private), for example "material-ordering".
2. Add file > Upload files. Unzip this project and drag EVERYTHING in, including the .github folder.
   If .github does not upload: Add file > Create new file, type  .github/workflows/build-apk.yml  as the name and paste the file's contents.
3. Settings > Secrets and variables > Actions > New repository secret. Add three secrets:
   - GOOGLE_SERVICES_JSON  = the whole text of google-services.json (open in Notepad, copy all)
   - SUPABASE_URL          = Project URL from Supabase > Project Settings > API
   - SUPABASE_ANON_KEY     = the anon public key from the same page
4. Actions tab > "Build Android APK" > Run workflow. It takes 5 to 10 minutes.
5. Open the finished run > Artifacts > material-ordering-apk. Unzip it and install app-debug.apk on the phone.
   Uninstall the old FreeWebToApk app first. Allow "install unknown apps" if asked.
6. To update the app later, change files in the repository (or upload again) and run the workflow again.
   The new APK installs over the old one.

## 4. Send alerts from Supabase
1. Edge Functions > Deploy a new function > Via Editor. Name it  notify . Paste supabase/functions/notify/index.ts. Deploy.
2. Open the function's settings and turn OFF "Verify JWT" (the function protects itself with a secret).
3. Edge Functions > Secrets > add:
   - FCM_SERVICE_ACCOUNT = the whole text of the Firebase private key file from step 2.3
   - PUSH_SECRET         = any long random text you make up
4. SQL Editor: run this once with your own values:
       insert into app_config (key, value) values
         ('push_url',    'https://YOUR-PROJECT-REF.supabase.co/functions/v1/notify'),
         ('push_secret', 'THE-SAME-RANDOM-TEXT-AS-PUSH_SECRET')
       on conflict (key) do update set value = excluded.value;
5. Delete the downloaded Firebase private key file from your computer.

## 5. Test
1. On phone A log in as MH Staging and allow notifications. Close the app.
2. On phone B log in as MH Production and order a staging item.
3. Phone A should show an alert. In Supabase run  select * from devices;  to see registered phones.
4. If nothing arrives, check Edge Functions > notify > Logs and send me the message.

## Notes
- Anyone with access to the repository can see release.keystore. Your keys and URLs stay hidden in GitHub Secrets. Keep the repository Private.
- Alerts with the app closed need Android notification permission, and on some phones (Xiaomi, Oppo, Vivo, Huawei)
  battery optimisation must be turned off for the app.
- The anon key is meant to be public. Security comes from the row level rules in schema.sql.
- Free Supabase projects pause after about 7 days of no activity.
