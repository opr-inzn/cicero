# Privacy

[Cicero Help](README.md) › Privacy

Cicero has no accounts and no ads. To count how many people use it, and how often it crashes or freezes, it sends short notes, and one switch turns that off. A report on a problem goes only by email, when you send it yourself. If you turn on [Sync across Macs](activating.md#sync-across-macs), your cloud service or network drive transfers the library between your Macs.

The full [privacy policy](https://cicero.maximilianinzinger.com/privacy), for Cicero and its website, is on the website. **Help → Privacy Policy** opens it.

## When Cicero goes online

- **Each time it opens**, to count how many people use Cicero, and when it finds that it crashed or froze, to count how often and see where in its code, while **Share usage statistics** is on, under **Updates** in **Preferences → General**. It’s on at first. See [Usage statistics](#usage-statistics).
- **To check GitHub for a new version** of Cicero, and to download it. While **Install updates automatically** is on, Cicero downloads it by itself, else only when you choose to install it. Cicero checks by itself, each time it opens and every 4 hours while it stays open, as long as **Check for updates automatically** is on, under **Updates** in **Preferences → General**. It’s on at first. Turn it off, and Cicero only checks when you choose **Cicero → Check for Updates**.
- **To get a text from Wikipedia**, when you choose **Wikipedia** in the preview text’s **Presets** menu or on a font page, or use `cicero compare --sample wikipedia`. Cicero asks Wikipedia for a random article in the language you chose. Wikipedia receives your IP address and Cicero’s version, but the request doesn’t include your fonts, your library or anything you typed. See the [Wikimedia privacy policy](https://foundation.wikimedia.org/wiki/Policy:Privacy_policy).

The **Help** menu opens pages in your web browser, like this guide on GitHub and the privacy policy on Cicero’s website, and so do the links in **Preferences → Coverage** and in **About Cicero**. Cicero itself doesn’t load them.

## What your other Macs can see

Cicero has no sync server. It writes the font files and a hidden folder called **Cicero Sync** in the library you choose. The service that syncs that folder transfers the files. Anyone with access to the folder can read them.

The sync files include Mac names and identifiers, names of fonts and linked apps, folders, smart folder rules, tags, ratings, notes, coverage sets, foundry and classification changes, version choices and changes to which fonts are on. Keep private information out of notes in a shared library.

**Remove** in **Preferences → Sync** disconnects a Mac from Cicero’s library. To take away access to the files, also stop sharing the folder with that Mac through the service. Turning off sync here leaves the shared folder in place.

## Apple Intelligence

To recognize the classification of fonts nothing else classifies, Cicero on macOS 26 or later gives the language model Apple Intelligence keeps on your Mac each family’s name, foundry, designer and style names. The model runs on your Mac, so nothing is sent. Cicero also recognizes classifications from the shapes of the letters, with a model of its own that comes with it, on your Mac too. To stop both, turn off **Classify fonts automatically** in **Preferences → General**; Cicero then forgets the classifications it recognized. Without Apple Intelligence, and on macOS 15, Cicero recognizes them from the letters only.

## Usage statistics

Each time Cicero opens, it sends [TelemetryDeck](https://telemetrydeck.com), a German service for counting an app’s users, a note with:

- Cicero’s version and build number
- the version of macOS
- the first two different languages in your Mac’s list of preferred languages, without the country, like German and English, so we know which languages to translate Cicero into next
- how you use Cicero’s Library: whether it’s set up, whether new fonts go into it, and whether it syncs
- a random number Cicero made on your Mac, hashed, so each Mac counts once however often it opens Cicero

The first time, it also sends a second note saying your Mac is new, with that day’s date, to count how many people start using Cicero.

When Cicero quit unexpectedly or stopped responding for 2 seconds or more, it sends one more note for each time, with the same information except about sync and Cicero’s Library, the build number of the version that had the problem, and where in Cicero’s code it went wrong: the type of crash, or for how many seconds Cicero stopped responding, and up to 6 places in Cicero’s own code, as numbers. The note doesn’t include the error message, or anything about your files or fonts. It goes even if you don’t send the [problem report](#problem-reports).

That’s all: not your name, your Mac’s name, where you are, which fonts or how many you have, or where your folders are. TelemetryDeck sees your IP address, as any website does, but doesn’t store it, and hashes the number again before it keeps it. The code that sends the note is in [UsageStatistics.swift](https://github.com/opr-inzn/cicero/blob/main/Sources/Cicero/App/UsageStatistics.swift).

To stop it, open **Preferences → General** and, under **Updates**, turn off **Share usage statistics**. Cicero sends nothing more, and forgets the random number. If you turn it on again, it makes a new one.

## Problem reports

When Cicero quit unexpectedly or stopped responding for 2 seconds or more, macOS makes a report on it, which stays on your Mac. The next time Cicero opens, it copies the report and asks if you want to send it:

- **Send by Email** opens a new email in your mail app, with the report attached. Read it if you like, then send it or not. Cicero never sends it by itself.
- **Don’t Send** deletes Cicero’s copy.

A report says what Cicero was doing when it crashed or froze: the code it ran, your version of Cicero and macOS, and your Mac’s model. It can also include the name of a file or font Cicero was working with. Cicero replaces your home folder’s path with “~”.

## What Cicero keeps on your Mac

| Where | What |
| --- | --- |
| `~/Library/Application Support/Cicero` | Your folders, smart folders, tags, coverage sets, locations, added fonts and settings, and a note of the fonts Cicero turned on, so it can turn them off correctly. Also the setup Cicero saves before an import, a restore, joining sync, some updates and switching the update track, in **Backups**, and problem reports waiting for your answer, in **Problem Reports**. |
| `~/Cicero/Library` | The fonts Cicero installs in [Cicero’s Library](activating.md#ciceros-library), unless you moved it. |
| `~/Cicero/Inactive` | The fonts Cicero moved out of an app’s own font folder to turn them off there (see [The Inactive folder](activating.md#the-inactive-folder)). |
| `~/Library/Caches/Cicero` | What Cicero read from your font files, like names, characters and the shapes of their letters, so it doesn’t have to read them again, your font list as Cicero last found it, to show as soon as it opens, and the classifications Apple Intelligence recognized. **Fonts → Rebuild Library** reads everything again. |

Cicero’s preferences, like the appearance and the preview options, are kept the usual macOS way, and so is the random number for the usage statistics.

Cicero saves backups and exports where you choose. If you choose a folder that syncs, its service can copy those files to your other devices too.

## When macOS asks for permission

- **Clearing the Microsoft Office font caches:** Office’s folders are protected. macOS 15 and 26 ask before Cicero looks inside them. macOS 27 doesn’t ask and may refuse. You can manage access in **System Settings → Privacy & Security**. Cicero only looks after you check **Microsoft Office** and click **Clear**.
- **Clearing the macOS font caches for all users** needs an administrator password.
- **Fonts kept in your Documents, Desktop or Downloads folder**, like font files you added from a download, a folder you added as a location, or Cicero’s Library if you moved it there: macOS asks the first time Cicero needs access. Allow it to read the fonts and, if you keep a shared library here, to save changes to it. macOS remembers your answer, through updates too; to change it, go to **System Settings → Privacy & Security → Files & Folders**.
- **Fonts documents use in Adobe apps:** macOS asks the first time whether Cicero may control each app. Cicero only asks the app which fonts its open documents use, or which files they are, and changes nothing in it.
- **Open at login** may need your approval in **System Settings → General → Login Items & Extensions**.
