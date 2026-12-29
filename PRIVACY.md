# Psyche privacy policy

Updated 28 December 2026. This notice describes the open-source Psyche app. A distributor can change the code, endpoints or diagnostics settings. Check the source and configuration of the build you use.

## Conversations and model providers

Psyche saves conversations, attachments, Bot settings, memories and workspace files on your device. When you use a model, the app can send the prompt, relevant history, instructions, memories, files, images and tool results to the endpoint configured for that model. A provider may route a request to another service. Different Bots in a room, sub-agents and voice features can use different providers. You can browse local conversations without granting an AI service permission to receive them.

Before sending content to a model endpoint for the first time, Psyche asks for permission on this device. The prompt identifies the destination. The same permission covers group conversations, background jobs and delegated tasks that use that model and endpoint. Dedicated image and voice requests have separate prompts. Signing in, checking quotas and listing models can contact the service separately from sending chat content.

Choosing **Revoke AI sharing permissions** in **Settings → Providers** clears the saved decisions. Subsequent requests require approval again. Check each destination before sending, including after importing settings or connecting another device. The service receives the network request and can process or retain its contents under its own terms. Remove a provider in Settings to stop using it. Revoke its credentials with the service to invalidate them. Deleting a chat locally cannot recall a request already delivered.

## Tools and device permissions

Commands can run in the embedded Linux environment. Browser actions, MCP servers, mounted folders and network tools can read files, change data or send requests to other systems. A tool result can become part of a conversation and be passed to its approved model or included in sync and backups. Review each Bot's tool access and approval mode before working with private material. In **Settings → Permissions**, choose whether a tool is blocked, asks for each use, or can run without asking.

If you grant access, tools can use device features such as photos, the microphone, calendar, reminders, location, HealthKit and HomeKit. Voice services can receive recordings or text. Background location can be used to keep tasks active when enabled. You can change tool permissions in Psyche and revoke system permissions in iOS Settings. Avoid using personal health information in conversations that are shared, synced or backed up.

Files shared with Psyche are staged in its shared app container. A browser tool that exports cookies can create a temporary file accessible to the local shell. Do not run untrusted commands in a workspace containing sensitive files. Files you place in a synced or exported folder may themselves contain secrets.

## Music and photo reviews

Open Library tools from the chat’s plus button to work outside the conversation. With permission, Psyche reads your music library and playback history to find recordings, compare versions and organize playlists. It reads text from import screenshots on your device. Starting a match or catalog search sends the search text, song names, artists or Apple Music identifiers to Apple. Browsing synced folders, favorites or ratings and saving changes also uses Apple Music.

You review and confirm changes to your library, favorites, ratings, playlists and folders. Removing a playlist entry leaves the song in your library. Music can also add playlist songs to your library depending on your settings. Sync Library can carry changes to your other devices. A playlist cover you select and confirm is sent to Apple Music and may be visible to people who can see that playlist.

Builds labeled “Experimental music controls” use undocumented Apple interfaces. Removing a library song can also remove playlist entries and favorites. Changing a Music auto-add setting requires a separate confirmation and affects future actions outside Psyche. When you ask a Bot to check one of these settings, the review can return that setting’s status. Psyche uses its own MusicKit authorization. If a change cannot be verified, check Music before repeating it.

If you confirm “Remove and rebuild playlist entries”, Psyche first saves a protected recovery record on the device. It includes the music library and storefront identifiers, selected song titles, artists and albums, affected playlist names, item identifiers, order and progress. Psyche excludes the record from device backups and clears it after verifying recovery. After an interruption you can reopen the same option to continue or discard the record. Recovery does not change automatic addition settings. The recovery record and read-only device details are not sent to the Bot.

Photo cleanup compares accessible photos on this device. It uses small images and may read original files to confirm identical copies. If you allow iCloud downloads, Photos may retrieve missing data from Apple. The review keeps comparison data in memory for the session. You can create an album of keepers or mark individual photos for removal. Deletions require confirmation and can sync through iCloud Photos.

When a Bot opens a review, the review returns a short status and counts to that conversation. It does not return your music or photo library, play history, item identifiers, pictures, cover artwork or your edits to the song list. Text and images you separately send in chat, including a playlist screenshot sent as a message, are covered by the conversation and provider settings above. Change Music or Photos access in iOS Settings.

## Credentials, sync and backups

Psyche uses the iOS Keychain for provider credentials. Eligible entries can sync through iCloud Keychain independently of Psyche's own sync switch. If you enable iCloud Sync, selected app data can be copied to your iCloud account and other connected devices. Turning off app sync does not disable iCloud Keychain or erase existing cloud data.

| Data | How Psyche handles it |
| --- | --- |
| Provider API keys and tokens | Stored in Keychain. Synchronizable items may reach your other devices through iCloud Keychain. A device without a usable credential may require you to sign in again. |
| Environment variables | Names and metadata can sync with the app. Values use Keychain and may sync through iCloud Keychain. |
| MCP authorization | Credentials use Keychain. Authorized servers can also have a local authorization file shared with the sandbox so it can refresh tokens. |
| Remote backup passwords | Saved in device-only Keychain items. Configure the destination again on another device. |
| Device identity | A device-local identifier distinguishes sync participants. Sync metadata can identify the device to other participants in the same account. |

New ordinary CloudKit records omit the dedicated provider and environment credential fields. Older versions could store encoded values there. Psyche can read older records for recovery and does not automatically erase them. An older client may still upload them. Configuration containing custom headers, body parameters or other potential credentials can remain pending on the originating device.

Backups can contain conversations, files and settings. Encrypted backups can include supported credentials if you select them. Ordinary exports exclude the supported credential stores, browser cookie exports and session files. This does not remove secrets you have pasted into messages or saved in your own files.

Anyone with access to a decrypted backup can read its contents. You choose where to store exports, including any remote destinations. Protect the backup and passphrase separately. Share backups only with trusted recipients.

## Network access and diagnostics

The app can contact model catalogues for updates, services you connect, websites you visit and tools you configure. Those services can see connection information such as your IP address. If you connect Tailscale or remote storage, their operators also handle network or storage data.

Crash reporting to a configured Sentry destination is off by default and requires your consent for that destination. You can turn it off in the app. When enabled, Psyche sends limited crash or hang summaries from MetricKit, including release information and available signal, exception, timing or code-offset details. It does not attach chat text, raw stacks or screenshots to these reports. Local logs, diagnostic exports and saved sync conflict copies can contain private content. Review and redact them before sharing.

## Retention, deletion and questions

Use the app's conversation, file, memory and provider controls to remove data you no longer need. Manage synced copies, exported backups and Keychain data separately. Ask each service directly about retention or deletion of data it received. Removing the app does not delete remote copies.

For general questions use https://github.com/imnotzhien/Psyche/issues without private details. For confidential security reports use https://github.com/imnotzhien/Psyche/security/advisories/new. Never include live credentials or complete backups.
