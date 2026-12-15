# Whereabouts for KOReader

See where the places in your book are, on an offline world map. Scan a book once, then glance at the map while you read.

**Version:** 1.1.0  
**Works with:** EPUB books. Looking up a single name also works in PDFs.  
**Needs:** a one-time 62 MB map download, and your own Google Gemini API key to scan books.

| The whole book | The page you are on |
|---|---|
| <img src="images/book-map.png" width="300" alt="World map with the places in Around the World in Eighty Days"> | <img src="images/page-map.png" width="300" alt="Map of India showing Allahabad, the last place mentioned"> |
| **A place and its line** | **Every place in the book** |
| <img src="images/place-card.png" width="300" alt="Card for Allahabad with the line it comes from"> | <img src="images/places-list.png" width="300" alt="List of places grouped by kind, with how often each is mentioned"> |

*Pictures: Around the World in Eighty Days, by Jules Verne.*

## What it does

- **Open Map** shows the places on your page, in the chapter or in the whole book. Tap a pin to see where it is and the line it comes from.
- **List of Mentions**, on a place's card, lists every time the place comes up in the book, with chapter, page and the words around it. Tap one to go to that page.
- **List of Places** shows every place from A to Z or by kind, with how often it is mentioned. Filter it to this page, this chapter or this book.
- **Scan Book** finds the places for you, once per book. You can keep reading, stop, and carry on later.
- **Scan This Chapter** does the same for one chapter.
- **Show on Map** looks up a name you select in the text and opens the map on it, with the book's other places around it. It needs no scan and no internet.
- **Edit** a pin to correct it, or hold your finger on the map to add a place. Your changes are kept if you scan again.
- **Spoiler Guard** hides places that come up after your page. It is off until you turn it on, and each book has its own setting.

After a scan, the map and the list work without internet.

## Install

1. Install **Whereabouts** from the Storefront plugin, or do it by hand: download `Whereabouts_v1.1.0_Manual_Install.zip` from [Releases](https://github.com/kar1walsh/whereabouts.koplugin/releases), unzip it, and copy the `whereabouts.koplugin` folder into `koreader/plugins/`.
2. Restart KOReader and open a book.
3. Open **Tools → Whereabouts → Open Map**. The first time, it offers to download the world map. You can keep reading while it downloads, and carry on later if the Wi-Fi drops.

If the download does not work on your device, get the zip from [whereabouts-map](https://github.com/kar1walsh/whereabouts-map/releases) and unzip it into the `koreader` folder, so that `koreader/whereabouts_pack/pack.lua` exists.

To update, replace the whole `whereabouts.koplugin` folder. Your map, API key and scanned books are kept elsewhere.

## Scan a book

1. Create an API key in [Google AI Studio](https://aistudio.google.com/app/apikey).
2. Enter it in **Tools → Whereabouts → Settings → Gemini API Key**.
3. Open an EPUB and choose **Scan Book**. It tells you roughly how many requests it needs before anything is sent.

*Around the World in Eighty Days* took 8 requests. A very long history book may need 25 to 45. Google's limits and prices change, so check the [pricing page](https://ai.google.dev/gemini-api/docs/pricing) first.

## What is sent to Google

- **Book text is sent only when you start a scan.** Opening a book, turning a page or opening the map sends nothing.
- A scan sends the text of the chapters being scanned, with the book's title and author, to Google's Gemini API, using your own key.
- There is no other server, and no tracking. The map comes from GitHub.
- Your key is kept in KOReader's settings on your device. It is not encrypted, so take care when sharing settings or backups.
- Google may use text sent on its free tier to improve its products. Check its [terms](https://ai.google.dev/gemini-api/terms) before you scan.

## Good to know

- **Some places will be wrong.** Gemini can mistake a ship or a person for a place, or pick the wrong town of the same name. History books with many small places are the hardest. You can edit or remove any pin.
- **A hollow symbol is approximate**: Gemini's estimate, or a fictional place.
- **Google is sometimes busy.** The scan tries again three times, a minute apart, then stops. Finished chapters are kept: choose Scan Book to carry on.
- **The map shows today's borders.**
- **Other languages:** tested only with short sample texts so far. In scripts such as Russian, Greek and Japanese, places are shown as approximate.
- **Show on Map missing from the dictionary popup?** Turn it on in Search → Settings → Dictionary settings → Customize buttons.

## Tested on

Kindle Paperwhite 4 with KOReader 2026.07.1. It has not been tested on Kobo, Android or other devices yet. From 1.1.0, devices without `curl`, such as Kobo and Android, use KOReader's own connection for scans and the map download. Reports from those devices are very welcome.

## Report a problem

[Open an issue](https://github.com/kar1walsh/whereabouts.koplugin/issues) with your device, your KOReader version, what you tapped and the message you saw. Please don't post your API key or long passages from a book.

## How it was made

The idea, the design decisions and the testing on a Kindle are the maintainer's. The code was written with a lot of help from Anthropic's Claude. Corrections and improvements are welcome.

## Credits and licence

- Places: [GeoNames](https://www.geonames.org), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), filtered and modified.
- Map data: [Natural Earth](https://www.naturalearthdata.com), public domain.
- Built for [KOReader](https://github.com/koreader/koreader).

Whereabouts is licensed under the GNU Affero General Public License v3.0. See [LICENSE](LICENSE).
