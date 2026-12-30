package com.shirmusic.kosher

/** Words that show a shop entry isn't a singer (from the original Kotlin filter, see swift/ShirKosher/Tools/kotlin). */
internal object Lists {
    val junkNames =
        setOf(
            "artists", "case", "route", "tours", "heidi", "mona", "acapella", "harmonica", "nostalgia", "deejays",
            "shabbos", "nondrm", "expires and nondrm", "na", "sefer", "skullcandy", "circle", "loop", "y2k", "az",
            "jam", "zing", "olturix", "tellur", "fulminare", "zealot", "chassidic", "breslov", "carlebach",
            "for kids in yiddish", "new kids titles", "chol hamoed special", "concord music", "kosher vids",
        )
    val keepUpperCase = setOf("MBD", "HASC")
    val labelMarkers = listOf(
        "production", "studio", " films", "graphic", "entertainment", " media", "samvix", "toveedo", "iceberg",
        "greentec", "goldstar", "naki radio", " zing", "shazak", "cchf", "bonei olam", "chofetz chaim",
        "project inspire", "torah umesorah", "aderet", "sameach", "regal", "chazak", "neuhaus", "singular",
        "dream catch", "double m", "factor", "morah music", "zichron", "mostlymusic", "mostly music", "garbose",
        "kol neshama", "limelight", "mrm music", "menucha", "hachai", "judaica press", "artscroll", "israel bookshop",
    )
    val categoryMarkers = listOf(
        "book", "novel", "thriller", "dvd", " cd ", "mp3", "usb", "video", "player", "speaker", "charger", "cable",
        "headphone", "earphone", "microphone", "memory", "flash drive", "flashlight", "playjector", "electronic",
        "blowout", "featured", "assorted", " section", " new ", "newly", "popular ", " top ", "pre-order",
        "coming soon", "wholesale", "daily deal", "cyber", "black friday", "gift card", "cross-sell", "one product",
        "test ", "available", "owned by", " singles", "single song", "single cover", "sheet music", "songbook",
        "playbook", "playback", " services", " tours", "digital album", "download", "chanuk", "pesach", "passover",
        "succos", "sukkos", "sukkah", "shavuos", "purim", "lag baomer", "lag ba", "tisha", "rosh hashana",
        "yom kippur", "three weeks", "tu b", "shabbos ", "wedding", "holiday", "seasonal", "midwinter", "mid winter",
        "fall sale", "toys", "fitness", "workout", "comedy", "humor", "documentar", "concert", "musical", "parenting",
        "halacha", "history", "holocaust", "inspiration", "middos", "biography", "cookbook", "haggad", "megil",
        "pirkei", "parsha", "torah related", "torah/tanach", "torah live", " program", "rental", "wonders",
        "products", "owned", "album download", "niflaos", "shape kosher", "short stories", "tween", "teen novel",
        "stage of life", "living torah", "museum", "endnote", "emunah", "eternity", "growth", "grovais", "growise",
        "portable",
    )
    val categoryExact = setOf(
        "music", "audio", "videos", "all", "free", "english", "yiddish", "israeli", "israel", "kosher", "children",
        "childrens videos", "children books", "comics", "instrumental", "instrumental music", "dance/fitness",
        "female music", "female vocalists", "solo artists", "services", "new", "fitness", "humor sale",
        "high holidays", "holidays", "weddings +", "womens only", "womens performances", "women's cinema",
        "mp3 collections", "mp3 players", "usb collections", "video downloads", "video rentals", "digital album",
        "one product", "test collection", "audio books", "nigun music", "naki radio", "groups", "choirs", "cantorial",
        "sephardic/ladino", "klezmer/jazz", "yiddish music", "yiddish concerts", "hebrew videos", "kids titles",
        "boys only", "on sale", "new albums", "audio book",
    )
}
