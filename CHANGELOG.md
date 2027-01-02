# Changelog

## 2.8.6

**Fixed**
- Gemini sometimes names a place but leaves out the sentence it comes from. Most of those places were dropped, and a long chapter could lose many at once. If Gemini says which place it means, Whereabouts now finds the sentence in the book itself and runs its usual checks on it.

## 2.8.5

**New**
- **Settings → Page View Places** turns the card at the bottom of Page view on or off. It is on at first. When it is off, the map opens where most of the page's places are, and the target button shows them all.

**Changed**
- The on/off settings are in a tidier order.

## 2.8.4

**Changed**
- When Google refuses an API key, the message now also says so in plain words and what to do about it. Before, it showed only Google's own text about an "OAuth 2 access token". A new key can take a minute to start working.
- When My Atlas is empty, it now says that only places Gemini found come into it, and that places found by **Scan Offline** do not.
- The README says that the API key setting is only there while a book is open.

## 2.8.3

**New**
- A book can now be finished when Gemini refuses to read part of it because of what is in it. Before, one refused chapter kept the map at Not Complete for ever.
  - What is refused is asked for again, in smaller pieces, so one chapter does not hold back the others sent with it. Only what Gemini refuses twice by itself is passed over.
  - A chapter that was passed over still gets pins: your device looks in it for places that Gemini found in the other chapters. A place named only in that chapter will be missing.
  - The message at the end says which chapter Gemini would not read. To ask for it again, open it and choose **Scan Chapter**.
  - This can add up to 20 requests to a scan. Past that, it asks you first.
- If Gemini refuses the final check, it is asked once more with only the place names. If it refuses that too, the map is finished without the check, and the message says that a few places may be wrong.
- If Gemini refuses a picture of the book's own map, that picture is left out and the scan goes on.

**Fixed**
- An unreadable answer from Gemini no longer ends the scan while other chapters are still waiting to be sent.
- In Japanese, Chinese and Korean, messages that count something now show the right number instead of always 1.

## 2.8.2

**Fixed**
- In a long chapter, a place Gemini passed over near the start and placed further on is now known from where the text first names it. Before, Spoiler Guard hid it until the later passage. Books you have already scanned need a new scan for this one.
- A big city named together with a known place of the same country, as in "Leeds and London", now counts as a place without "in" or "to" before it.
- An invented place goes to the county the book itself names right after it, as in "Casterbridge, Dorset", when it was pinned somewhere else. The final check no longer takes such a place off the map for a wrong pin.
- The last two also put right books you have already scanned, when you open their map.

**Changed**
- KOReader's log (`crash.log`) now has a line for every Gemini request of a scan: the model, what it was for and whether it was answered. It helps when Google says that a daily limit is reached. Your key and the book's text are not in these lines.

## 2.8.1

**New**
- **Several places on a page**: the map's **Page** view now opens on the first place the page names, with a card at the bottom ("1 of 3 on this page"). Tap its arrows or swipe across it for the next place, and tap the name for its details.
- **Fewer messages while you read**: a scan runs in the background without opening a progress screen or saying that it is trying again. One message comes up at the end: that it has finished, or why it could not be completed. To see how a scan is going, tap **Scan Book for Places** while it runs.

**Fixed**
- A place could be missing in one chapter although Gemini had placed it, when nothing in that chapter's text, such as "in" or "to" before the name, showed that it was a place. If another chapter shows it, it now counts in both. Books you have already scanned are put right when you open their map, with no new scan.
- With Spoiler Guard on, a place named on your page could be left out when the sentence the scan saved for it came later. It is now shown, without that sentence.

## 2.8.0

**New**
- **Guided first setup**: if you have no API key yet, Whereabouts takes you through the world map, the key and a first scan, one step after the other. **Not Now** leaves it.
- **Place cards** show the whole sentence a place comes from, read from your own book, and a short chapter name such as "Chapter X". Books you have already scanned get this too, with no new scan. With Spoiler Guard on, a sentence that runs past your page stays short.

**Fixed: scanning**
- A new scan of a finished book that failed at once showed it as 0% done.
- A scan stopped when the device went to sleep. It now carries on after it wakes and has Wi-Fi.
- An Auto Scan that failed once was never tried again. It now gets up to 3 tries.
- With no API key, you were only told where to add one. There is now an **Enter Key** button.

**Fixed: saving and syncing**
- A damaged book file left nothing able to be saved. The last good copy is now used.
- Choosing a place for a name could be lost if another device's map arrived meanwhile.
- A connection dropping just after a map was sent could wrongly ask which map to keep.
- A half-scanned long chapter sent its quotes, encrypted, when syncing. Quotes stay on the device.
- A map too large to sync said to check Wi-Fi. It now says what is wrong.

**Fixed: map and sleep screen**
- On a KOReader too old to unpack the world map, it was downloaded and then deleted as damaged. You are now told to update KOReader first.
- A slow drag of the map was ignored.
- The map sleep screen showed finished or on-hold books that KOReader is set to hide.
- With **Show My Atlas** as the sleep screen, deleting the last book gave the ordinary sleep screen.

**Menus**
- The two offline scans are now one, **Scan Offline**.
- The My Atlas sleep screen settings show only while My Atlas is the sleep screen.

## 2.7.2

**Scanning**
- Fixed: Hell, Heaven and other names of the afterlife were pinned to real towns, such as Hell in Michigan. Now they are left off the map, unless the book clearly means a town ("Hell, Michigan"). **Scan Book Offline** never pins them; to add such a town yourself, select its name and choose **Show on Map**.
- Fixed: a book whose last pages list the publisher's addresses could get stuck at 90%, because the final check's answer was turned down. New scans also skip pages called "About the Publisher".
- Fixed: when the final check found a pin in the wrong spot, the passages went off the map with it. Now they move to the right pin, if the book clearly has one.

## 2.7.1

**Coordinates**
- Fixed: if a book's scan was deleted on one device, and something was then added to its map there before it had synced, the new map could replace the book's full map on your other devices without asking. Now you are asked which map to keep.

## 2.7.0

**Coordinates**
- **Sync All Books** syncs the maps of every book on the device at once, instead of one book at a time as you open them. With no book open, it is under **Tools → Whereabouts** in KOReader's main menu; in a book, under **Settings → Coordinates**. There is a gesture for it too.
- It runs in the background, so you can keep reading, and open or close books. Choose it again to see how far it is or to stop it. If Wi-Fi goes, it waits and carries on when Wi-Fi is back.
- Books you haven't opened yet get their maps too, and KOReader still shows them as new.
- When a map was changed on two devices, the question which one to keep now says whether each is **Pinned** (Gemini has scanned the book) or **Unpinned**, and counts only the places the map shows.
- Fixed: a map copied onto a device by hand, or the map of a book that was deleted and put back, was not synced.

**My Atlas**
- **My Atlas** also opens without a book, under **Tools → Whereabouts** in KOReader's main menu.

## 2.6.5

**My Atlas**
- A new **shuffle** button (two crossing arrows) goes to a random place from your books, close up, with a card like the sleep screen's: the place, a quote and the book it is in. A place with no quote comes with its name and book.
- Every place comes up once before any comes again. It picks from the places that Atlas Settings show.
- Tap the card, or the button again, for another place. Drag the map, or tap beside the card, to put it away.

## 2.6.4

**World map**
- **+** and **−** zoom in smaller steps: three taps now cover what one did. Pinching with two fingers still moves as far as before.
- You can zoom in 4 times closer, which pulls apart places that are near each other, such as parts of a city. The closest zooms enlarge the most detailed map there is, so they show no more detail, and the map's own lettering gets large.
- The first tap of **+** moves towards the book's places in a small step too, instead of jumping to them.

## 2.6.3

**Scanning**
- **Auto Scan**, under **More Scans**, scans each new book by itself the first time you open it, in the background while you read. It is off until you turn it on.
- It sends the book's text to Google with your own API key, without asking first, and uses your requests.
- Books you opened before are not scanned by themselves.
- Without Wi-Fi it waits. If you close the book before the end, it goes on the next time you open it. If you stop the scan, or it fails, it does not start again by itself.
- With Coordinates, it first checks whether another of your devices has scanned the book.

## 2.6.2

**My Atlas**
- New page **Settings → Atlas Settings**, under Map Sleep Screen.
- **Places to Show**: choose which of towns, cities, capitals and countries My Atlas shows.
- **Finished Books Only**: leaves out the books you are still reading. A book counts as finished when you reach its last chapter, or mark it as finished in KOReader.
- **Keep Deleted Books in My Atlas** is now on this page too.
- These also apply to My Atlas as a sleep screen. Nothing is deleted: what you leave out comes back when you turn it on again.

## 2.6.1

**Sleep screen**
- On a Kindle with ads, **Map Sleep Screen** is offered again, and the map is shown instead of Amazon's sleep screen while it is on.
- With no book open, the sleep screen shows the last book's map, or My Atlas when that book is gone.
- KOReader no longer crashes if the device goes to sleep, or you close the picture, just as the Endpaper Map or a book's own map is coming up.

**Your books**
- A book's scan now goes along when you rename, move or copy the book in KOReader, and is found when you change where KOReader keeps its book data.
- Deleting a book in KOReader deletes its scan too. Deleting a PDF no longer deletes the scan of an EPUB with the same name.
- My Atlas shows the books on this device. The places of a deleted book come back if you put the book back, or turn on the new setting **Keep Deleted Books in My Atlas** to always see them.

**Coordinates**
- Some quotes went missing when a map came from another device. They come back the next time you open the book.
- Syncing a long book no longer freezes the page for a few seconds.
- You are no longer asked to choose between two maps that are the same.
- My Atlas now ends up the same on every device, also for a finished book you change later.

**Spoiler Guard**
- A quote that goes on after your page is not shown until you get there.

**Gestures**
- New under KOReader's gestures: **Whereabouts: Open Menu**, **My Atlas**, **Spoiler Guard On/Off** and **Sync Coordinates**.

## 2.6.0

**Coordinates: the same maps on all your devices**
- Scan a book on one device and its map comes to your others. Choose **Settings → Coordinates (Sync Devices) → Get Coordinates**, and type the code on the other device. It is off until you do this, and needs no account.
- It syncs by itself when Wi-Fi is already on, or at once with **Sync Coordinates**. If a map was changed on two devices, you choose which to keep.
- What is sent is locked with your code before it leaves the device. The book's text, the quotes and your Gemini key are never sent. See the README for exactly what is sent and where.

**My Atlas**
- A world map of the countries, capitals, cities and towns from all your scanned books, as far as you've read them. Its list has a filter for each kind. Books you scanned and finished before this version are added too.

**Sleep screen**
- The book's map now moves with the story and shows the part of the world your chapter is in, with a line from the book. Turn off **Zoom In on the Story** for the whole book's map, as before.
- It can show My Atlas instead: another place each time, with a quote from the book it is in.
- **Endpaper Map**: when you finish a scanned book, a map of all its places comes up once and is saved as a picture.
- On Android and PocketBook, which draw their own sleep screen, only the Endpaper Map is offered.

**Places**
- **Hide from Map**, under Edit, keeps a place off the map. It stays in the List of Places, marked (Hidden).
- The map always uses the book's own name for a place. Its card shows today's name.
- Places a scan passed over in some chapters are filled in, also for books you've already scanned.
- A place named on your page now counts for that page, even when its sentence ends on the next one.

**Books**
- A scan works out whether a book is history or fiction. **Spoiler Guard** is now on for fiction and off for history, until you change it for a book. Books you've already scanned keep what they had.
- Hold a map in the **Maps** list to make it the one a book opens on.

**Menu and fixes**
- The menu and Settings are in a simpler order. Scale is now called **Map Scale**.
- A book's saved file left empty by a power cut no longer stops new places from being saved.

## 2.5.0

**Map Sleep Screen**
- New setting **Map Sleep Screen**, off until you turn it on. When the device sleeps, it shows the book's map with its places up to your page, and a strip below with the cover, title, chapter, "Chapter 14 of 40", how far you are and a progress bar.
- It is always the whole book's map, whatever Map Opens On says, and never shows places further on, even with Spoiler Guard off. A book with no places yet gets a plain map.
- Nothing is sent: it only uses places already found. On power off or restart, for a book you've excluded from sleep screens, or if anything goes wrong, KOReader's own sleep screen is shown.
- The chapter count is the entries of the book's own table of contents, so title and contents pages count too.

## 2.4.2

**The map**
- Where the whole world is narrower than the screen, a place that shows twice, such as Yokohama at both edges, is named only once, nearest the middle. The other copy is a small dot.

## 2.4.1

**Fewer wrong places**
- A ship named after a place, such as the steamer *China* in Around the World in Eighty Days, is no longer put on the map as that place.
- A person with a title, such as "Lord Albemarle", is no longer put on the map. Places like "Lord Howe Island" still are.
- An ocean or sea that Gemini puts far inland is left off the map, and an ocean is never matched to a town or county of the same name, such as Atlantic County.

## 2.4.0

**Opening the map**
- New setting **Map Opens On**: Default, Page, Chapter or Book. Default works as before: the map opens on the page, or on the chapter or the whole book when there is nothing to show. Page, Chapter or Book always opens on that view.
- On a page or in a chapter that names no places, the map now shows the last place mentioned even when it was in an earlier chapter. Before, it only looked back ten pages and otherwise went to another view.

**Places**
- **Change Symbol**: a place shown with the square Other symbol can be given another one, such as City or Town. Edit the place and choose Change Symbol. Only Other places can be changed, and your choice is kept if you scan again.
- A name that comes straight after a dash or a curly quote, such as "across town—Miller Flats", is no longer missed. Names followed by Flats, Heights, Meadows, Butte, Ridge or Hollow are now taken as places.

## 2.3.0

**Scanning**
- The menu shows how much of a book is done, such as "Scan Book for Places (45%, Not Complete)". It reaches 100% only when every chapter is scanned, the places are checked, and they are pinned on the book's own maps.
- Tap the scan in the menu while it runs to see its progress, the chapters it is working on and what it is waiting for, with Stop Scan, Refresh and Close.
- Places are now pinned on a book's own maps by themselves at the end of a scan, or when you add a map to a scanned book. The estimate before a scan includes these requests, 1 per map.
- If something is missed or Google stops the scan, the message starts with how much is done and has a Scan Again button.
- The first time you open the map for a book, it offers to scan it. A finished scan asks whether to open the map or keep reading.
- When Google is busy, the scan tries again after 15, 30 and 60 seconds, instead of a minute each time.
- Google's own messages are shown as they are.

**Scans without internet**
- Scan Book Offline and Scan Chapter Offline, under More Scans, find names from the map's own place list. They need no internet and no Gemini API key. They miss places and make more mistakes, so their places are marked "Offline match, not checked by Gemini". Where Gemini has scanned a chapter, its places are shown instead.

**Missing and wrong places**
- A place named only in a heading, or in a passage Gemini quoted without the name, is no longer lost.
- A small lake, pass, fort, mission or historic site is no longer matched to one of the same name far away.

**Menu**
- Scan Chapter is now under More Scans. This Book holds Book's Maps and Where It's Set.
- Gemini Models is no longer in Settings: every scan uses the models Whereabouts is made for.
- The world map is in Settings only when there is one to download or update. Its version is in About.

## 2.2.2

**Missing places**
- Towns that a book calls by a shortened name are easier to find. If the book says "East Glacier", a scan now offers Gemini East Glacier Park Village in Montana. Before, it offered only "Glacier", a town in Washington state.

## 2.2.1

**Missing places**
- Places that Gemini had found could be left off the map without a word. That no longer happens when:
  - the book prints the name in capitals, as in a chapter heading;
  - Gemini gives a longer name than the book does, such as "East Glacier Park" or "Browning, Montana" where the book says "East Glacier" or "Browning".
- With Spoiler Guard on, a place now shows from the page that first names it. Before, it could stay hidden until a later mention.

## 2.2.0

**Map screen**
- The symbols under the map, and their words, are bigger. When they don't fit on one line they stand on two, and the line under the map is higher only then, so the map is as big as it can be.
- A scale in kilometres and miles, at the bottom left of the world map. It follows the zoom. Settings → Scale turns it off. Books' own maps have none.
- A place whose spot is approximate has a dashed ring around a smaller symbol, and known places are drawn on top of it.
- On a page that names no places, a card says which place was mentioned last, and goes by itself after 3 seconds. With Settings → Last Place Mentioned turned off there is no card, and the map opens on the chapter there.
- Page, Chapter and Book can always be tapped. A page or chapter without places shows the map without any. In a PDF, which has no chapters to go by, the switch has only the views with places.

**List of Places**
- Opened from the map, it starts on the view the map shows: page, chapter or book. Tapping a place keeps that view.

## 2.1.0

**World map**
- Every country has a name on the world map, in bold capitals, so countries and cities are easy to tell apart. When the map is zoomed far out, a small country with no room for its name appears once you zoom in.
- A Fade Map switch, beside Places, makes the map paler so the book's places stand out. Countries with one of the places shown keep their names in black. It is off until you turn it on, it is not shown while Places is off, and books' own maps never have it.
- Settings → Fade Map Switch removes the switch if you don't use it.

**Map screen**
- The line with the switches and symbols is bigger, and a tap just below a switch counts for the switch instead of Page or Chapter.
- Capitals, cities and towns have the same lettering; the symbols tell them apart. Settings → Bold Place Names makes all the book's places bold.
- With Places off, "Places Hidden" stands in the middle of the line.

## 2.0.0

**Books with their own maps**
- A book set in a fictional world, or with fictional places in the real one, can use the maps printed in it, up to 6, such as an overview and its close-ups.
- Scan Book for Places also works out where the book is set: Real World, Real World With Fictional Places, or Fictional World. It follows what most chapters say. Change it under This Book → Where It's Set; your choice always stays.
- After the scan, a fictional-world book offers to choose its maps from its pictures. A real-world book with fictional places is offered this when a picture is clearly a map. Any time: This Book → Book's Maps.
- Pin Places on the Maps sends each map picture to Google, 1 request per map, only after asking. Gemini finds where each place's name is printed and the place is pinned there. A place the map leaves out sits in a small cluster beside the place the book puts it by, marked approximate.
- Maps are named by the title printed on them, else their caption, else the places they show. Rename them on the Book's Maps screen.
- A map printed sideways is turned the right way up.
- Each place shows on the map that shows it best, a close-up before an overview. The map opens on the one most of the page's or chapter's places are on, filling the screen. The Maps button switches maps, and Show on … on a place card opens another map on the same place.
- List of Places lists places shown on another map under On Other Maps, and places no map shows under Not on the Map.
- In a fictional world, Show on Map looks only among the book's own places.

**Map screen**
- Maps, Fit All and List on the left; Page, Chapter and Book in the middle; −, + and Close on the right. On a book's map, + and − zoom in smaller steps.
- A Places switch, at the left under the map, hides the places so the map's own names show.
- Place names start with a capital letter, accented ones too. Bare compass directions ("East") are no longer shown as places.
- When Page, Chapter or Book moves to another map, a short message names it.
- When a map shows none of the book's places, it says why, instead of "No places yet".

**Elsewhere**
- Simpler menu: Open Map, List of Places, Scan Book for Places (Scan Again once done), Spoiler Guard, This Book, Settings, About. This Book holds Scan This Chapter, Book's Maps, Pin Places on the Maps and Where It's Set. The Gemini models are under Settings → Gemini Models.
- List of Places has a third order, In Story Order.
- Settings → Bold Place Names makes the names on the map bold.
- Shorter questions and messages throughout.

## 1.1.0

- Kobo and Android: scans and Download Map now work without `curl`. Where a device has no `curl`, Whereabouts uses KOReader's own connection, which checks Google's and GitHub's certificates the same way. Devices with `curl`, such as Kindles, keep using it.
- When a map is refused, the message now says which file is wrong and why, for example a file that was not copied whole. The details go to crash.log.
- List of Mentions, on a place card: every time the place's name comes up in the book, with its chapter, page and the words around it. Tap one to go to that page; Back returns. With the spoiler guard on, it stops at the page you are reading.
- Show on Map now opens the book map on the place, with Page, Chapter and Book as usual, instead of a map of that place alone.

## 1.0.0

- The first public version. The same as 0.9.0.

## 0.9.0

- Download Map, under Settings: gets the world map over Wi-Fi (62 MB) and puts it in place, so nothing has to be copied from a computer. It can be stopped and carried on later, and a damaged download never replaces a working map. Whereabouts offers it by itself when there is no map yet.
- The same entry shows the version of the map, and offers a newer one when there is one. Scanned books keep their places.
- List of Places says why it is empty when a book has no places yet.
- Google's own words for a "busy" answer go to crash.log.

## 0.8.2

- A passage Gemini refuses to read no longer stops the scan of the whole book.
- The last page of a book is scanned too.
- Badly made books: a table of contents with only "Cover" or "Contents" in it no longer means that nothing is scanned, and text before a table of contents that starts late is scanned.
- Books in Russian, Greek, Chinese, Japanese and other scripts can be scanned. Names in « » are counted.
- Error messages are shorter and say what to do. Google's own words go to crash.log.
- The key check no longer takes a Wi-Fi sign-in page for an answer from Google.

## 0.8.1

- Spoiler Guard is off unless you turn it on. Books where you chose on or off keep that.

## 0.8.0

- List of Places: This Page, This Chapter and This Book at the top choose which places are listed, each with how often it is mentioned there. It works for A–Z and By Kind.
- Oceans are listed under Rivers, Seas and Nature, and a new scan gives each one entry.

## 0.7.1

- The final check may take up to 7 minutes (it was 3): Gemini is sometimes slow, and the check was given up too early.
- The number of requests is estimated better for books with short closing notes.
- Scan Book also passes over numbered notes, lists of maps, sources and the Project Gutenberg licence.

## 0.7.0

- Everything now goes by the name Whereabouts: the folder is `whereabouts.koplugin`, and the map pack is `whereabouts_pack`. The API key, settings, saved places, map pack and gestures of earlier versions are taken over the first time KOReader opens a book. Delete the old `historymap.koplugin` folder when you update.

## 0.6.3

- Islands, rivers and regions far from the book's other places are no longer left out.
- The final check judges a name by passages from the whole book, not only the first ones.
- Scan Book passes over title pages, notes, the bibliography and the index, so it needs fewer requests. Scan This Chapter still reads them.
- When Google's service is busy, a scan waits a minute and sends the same request again, up to three times, before it stops. Any other error still stops it at once.
- **List of Places**, in the menu and beside the map's recentre button: every place in the book from A to Z, or grouped by kind with the most mentioned first. Tap one to see it on the map; hold it for its details and to edit or remove it.
- Invented places come out right more often: beside the real place Gemini names even when the position it gives is wrong, once, and under their whole name.
- A name the book uses for one place no longer gets a second pin close by.
- The final check uses a stronger model, Gemini 3.8 Flash, and the chapters stay on the faster 3.5 Flash-Lite. Both can be changed in Settings. A book scanned before offers **Finish Scan** again, for one request.
- "Mentioned N times" counts every time the book names a place, not only the passages Gemini quoted. Scan a book again to update its counts.

## 0.6.2

- Symbols for different places: a star for capitals, a ringed dot for cities, a dot for towns, a triangle for nature, a castle for historic sites, a square for the rest. Countries and regions are spaced capitals with no pin; seas, rivers and lakes are slanted. Approximate places are hollow. The key has its own strip under the map and lists only what is on the screen.
- **Show on Map** finds "the Gila" as well as "Gila".
- The number of requests shown before a scan no longer goes by the cover: it came out far too low for some books.
- On the first pages of a scanned book the map no longer asks you to scan it again.
- Zooming out stops at one whole world.
- Turning the screen while the map is open no longer leaves it sideways with buttons that do not work.
- The final check also says which places were capitals when the book is set; until then the stars are today's capitals.
- A new bar under the map: Page, Chapter and Book in one switch that shows where you are, larger icons, and buttons that never change place. The title in the corner only shows when it says something more, as "Last place mentioned" does.
- A cleaner map: place names, the title and the key have a thin white outline instead of a white box, names are a little smaller, and pins are slimmer.
- The final check labels every name in turn (place, person, army unit, vehicle, brand, newspaper, event and so on) instead of picking out the wrong ones, which missed many. Books checked by 0.6.0 or 0.6.1 offer **Finish Scan** once more: one request.
- A simpler pin card: the name, where it is, a quote from the book, how often and where first it is mentioned, and two buttons, **Edit** and **Close**.
- **Edit** holds Change Place, Mark as Fictional and Remove. Mark as Approximate is gone; places marked earlier stay as they are.
- **Show on Map** opens the best match straight away and asks only when several places fit. **Add to Book** on its card keeps the place on your map.

## 0.6.1

- Crowded places no longer show a number ("Saigon +3"). A big pin always has its name, and other places nearby are small dots that become named pins as you zoom in.

## 0.6.0

- Smarter about what is a place: at the end of **Scan Book**, Gemini looks at every place found together, with the passages they come from, and takes off what is not a place in this book or is pinned in the wrong spot. It is one extra request. A book scanned earlier offers **Finish Scan**, which does only this.
- Military units, newspapers and aircraft that an earlier scan put on the map are hidden.
- A page that only names somewhere far from the story opens on the last place of the story instead.
- Pins that touch are drawn as one ("Saigon +3"); tap it to choose. Names move to a free side of their pin.
- A simpler menu: Open Map, Scan Book, Scan This Chapter, Spoiler Guard, Settings, About. Needs review, the offline scan, match strictness and ignored words are gone. Words ignored earlier stay ignored.
- **Show on Map** offers a search when the name is not on the offline map.
- Shorter messages before and after a scan.

## 0.5.1

- On a page that names no place, **Open map** shows the last place mentioned before it, instead of the chapter.
- A place named in passing on the other side of the world no longer decides where the map opens or where **+** zooms in.
- Switching between Page, Chapter and Book keeps the map where it is, at the same zoom. ⌖ goes to the main area of the view, and a second tap shows every pin.

## 0.5.0

- **Open map** opens on the places named on the page you are reading. A page with none opens the chapter.
- **Page**, **Chapter** and **Book** buttons switch between the views.
- **+** zooms in on the place mentioned last. Once you drag the map, it zooms in where you are.
- The chapter view always opens on the part of the world where most of its places are. Before, it often showed the whole world.
- A key on the map explains the markers: a circle is a known location, a hollow square is approximate. Tapping a pin says why.

## 0.4.0

- The plugin is now called **Whereabouts** (it was History Map). The folder is still `historymap.koplugin`, so saved places, settings and gestures carry over.

## 0.3.1

- **Open map** starts on the area where most of the chapter's places are, instead of zooming out to fit a place named in passing. ⌖ shows them all.

## 0.3.0

- **Scan whole book with AI**: Gemini reads the book once and finds its places. The map then works offline. It needs your own API key.
- **Open map** shows the places in the chapter you are reading, with a button for the whole book.
- **Needs review** lists the names that could not be settled.
- If Gemini gets stuck repeating itself, the scan uses what is complete and carries on.
- The spoiler guard is now set for each book.
- Removed: Here and now, Journey so far and Travel speed. Gestures for the old views open the map. Saved places are kept.

## 0.2.3

- Much better place matching. Lonesome Dove went from 281 places, spread across the world, to about 125 that are nearly all on the trail through Texas, the plains and Montana.
- Learns the book's own region (for example the US, or Ireland) from the countries and states it names. Places outside that region are only shown when they are well known (a country, a capital or a big city: Ireland, Shanghai, Mexico City), so China is China, not China, Texas.
- A small town named by one word counts only after a place word ("in Ogallala", "to Dodge"). Big cities, states and countries count on their own.
- Characters are no longer places. The scan learns who the people are ("Lorena said", "Captain Call", "Pedro Flores"), and drops what it had already pinned for them.
- Everyday words, words in capitals, tribe and nationality names ("the Sioux", "a Pole") and titles ("the Queen") need a place word before them.
- "the Pecos", "the Platte", "the Canadian" are the rivers, and "Dodge" is Dodge City once Dodge City has come up. "Colorado" stays the state, but "the Colorado" is the river.
- Old names of big cities count ("Saigon" for Ho Chi Minh City), and countries show under their usual name ("Vietnam", not "Socialist Republic of Vietnam").
- Books set in more than one country work too: every mention counts towards the book's region, so in Ghost Soldiers the Philippines (Cabanatuan, Bataan, Manila, Luzon) sits beside the soldiers' home towns in the US.
- Names stored with a longer form are found: "Cabanatuan" (Cabanatuan City), "Palawan" (Palawan Island), "Philippines" (Republic of the Philippines). First names in lists of soldiers ("Ira Taylor", "Everett Keyes") and phrases like "Red Cross" and "Rising Sun" are no longer places, nor is "General MacArthur".
- New map pack **2026.12.2** (place list only; the map itself is unchanged): adds big provinces and counties (Bataan, Nueva Ecija, Pampanga), peninsulas and gulfs. 0.2.3 also works with the old pack, without those places.
- To see the change in a book scanned with an earlier version, run **Scan whole book** again. Hand edits are kept.

## 0.2.2

- Fixes the Kindle freezing during **Scan whole book**. Scans no longer start a background copy of KOReader for each chapter (on a Kindle short of memory, that copy could freeze the device). The scan now runs in KOReader itself in short steps, giving the screen back every tenth of a second, so the reader stays responsive and a tap still stops it.

## 0.2.1

- Scans no longer stop with "History Map hit an error" when the Kindle cannot start a background task (seen on Lonesome Dove at chapter 20). That chapter is now scanned in KOReader itself instead, and the reason is written to crash.log.
- Scans use much less memory: each chapter's results come back several times smaller, and memory is freed after every chapter.

## 0.2.0

- **Journey so far** (new gesture action: Map: journey so far): a route line through the places in reading order, with a timeline to step back through the chapters, and the distance and travel time of each leg.
- **Scan this chapter** and **Scan whole book**: find the places in a chapter or the whole book, fully offline. You can stop a scan and carry on later; finished chapters are kept.
- **Hand edits**: add a place (menu or by holding the map), change a place, mark one as fictional, or remove one. Your edits survive a rescan.
- **Ignored words**: remove a word from this book or from all books, and un-ignore words in Settings.
- **Settings** submenu: Spoiler guard, Travel speed, Match strictness (Strict, Normal, Loose) and Ignored words.
- Books opened with 0.1.0 keep their places.
- If you go back to 0.1.0 after using 0.2.0, each book's places start afresh.

## 0.1.0 (first offline release)

- **Show on map**: select or long-press a place name in a book and choose Show on map, from the dictionary popup or the highlight menu. The place is pinned on the map.
- **Here and now**: shows the places mentioned on the current page and earlier in the chapter (EPUB books).
  To avoid pinning characters, a single word is skipped when it is a common first name or a small place; Show on map still finds those.
- Works fully offline, using a separate map pack.
- Spoiler guard: hides places mentioned after your current position (on by default).
- Gesture actions: Open map, Map: here and now.
- Map: swipe to pan, zoom buttons and pinch to zoom, night mode.
- Tap a pin to see its place card.
