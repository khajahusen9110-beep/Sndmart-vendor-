package com.example.util

/**
 * Ready ideas for the website of every kind of shop, by store category key: what to type for the AI designer, an example
 * line for the banner, and which details customers look for on a product ("RAM", "Size", "Warranty").
 */
object WebsiteIdeas {
    data class Ideas(val looks: List<String>, val line: String, val specs: List<String>)

    private fun of(line: String, specs: String, vararg looks: String) = Ideas(looks.toList(), line, specs.split(",").map { it.trim() })

    val HOTEL = of("Since 1998, ghar jaisa swaad", "", "Royal, laal aur sunehra", "Street food, bold", "Ghar jaisa, halka rang")
    private val SHOP = of("Aapke mohalle ki dukaan", "Brand, Size, Colour, Material, Warranty", "Taaza aur hara", "Simple aur tez", "Tyohaar wala look")

    val BY_CATEGORY: Map<String, Ideas> = mapOf(
        "kirana" to of("Mahine ka poora ration, ek order mein", "Brand, Weight, Type, Best before", "Hara aur safed, saaf suthra", "Peela, offers upar dikhein", "Simple aur tez, chhote cards"),
        "vegetables_fruits" to of("Subah ki mandi, aapke ghar", "Weight, From, Type", "Taaza hara, badi photos", "Kisan ke khet jaisa", "Halka rang, gol photos"),
        "bakery_sweets" to of("Har khushi ke liye cake", "Weight, Flavour, Egg or eggless, Serves", "Gulabi aur cream, meetha look", "Royal, chocolate aur sunehra", "Bachchon ki party jaisa"),
        "dairy" to of("Subah ka doodh, samay par", "Fat, Weight, Type, Best before", "Neela aur safed, thanda look", "Gaon ka taaza doodh", "Simple aur saaf"),
        "dry_fruits" to of("Ghar aur gift ke liye mewa", "Weight, Grade, From, Pack", "Shahi, bhoora aur sunehra", "Gift box jaisa premium", "Halka cream, simple"),
        "meat_fish" to of("Aaj ka cut, aapki pasand ka", "Weight, Cut, Cleaned, Pieces", "Laal aur safed, saaf", "Kaala, bold", "Samundar jaisa neela"),
        "ice_cream" to of("Garmi ka meetha jawab", "Flavour, Quantity, Egg or eggless", "Gulabi, thanda aur mazedaar", "Bachchon wala rang birangi", "Neela aur safed, baraf jaisa"),
        "electronics" to of("Naye gadgets, apni dukaan se", "Model, Display, RAM, Storage, Battery, Colour, Warranty", "Kaala aur neela, tech look", "Safed, bilkul saaf", "Offers bade aur bold"),
        "stationery" to of("School aur office ka sab kuch", "Pages, Size, Class, Subject, Pack", "Neela aur peela, school jaisa", "Rang birangi, bachchon wala", "Simple aur saaf"),
        "baby_kids" to of("Chhoton ke liye pyaari cheezein", "Age, Size, Material, Colour, Pack", "Halka gulabi aur neela, pyaara", "Rang birangi, khilone jaisa", "Naram rang, simple"),
        "pets" to of("Aapke dost ka khayal", "For, Age, Weight, Flavour", "Orange, khush mizaaj", "Hara, natural look", "Paw prints wala mazedaar look"),
        "gifts_flowers" to of("Phoolon se kahiye", "Flowers, Colour, Size, Occasion", "Laal gulab, romantic", "Halka gulabi, naram", "Shaadi jaisa royal"),
        "personalised" to of("Aapki photo, aapka naam", "Size, Material, Frame, Print", "Yaadon jaisa garam rang", "Rang birangi, mazedaar", "Safed, photo par dhyan"),
        "printing" to of("Card, banner, print: jaisa aap chahein", "Size, Paper, Colour, Quantity, Finish", "Baingani, creative studio", "Kaala aur peela, bold", "Saaf, office jaisa"),
        "beauty" to of("Aapki roz ki chamak", "Shade, Quantity, Skin type, Brand", "Gulabi, naram aur classy", "Kaala aur sunehra, luxury", "Natural, halka hara"),
        "footwear" to of("Aapke size ka agla joda", "Size, Material, Colour, For", "Kaala aur safed, street style", "Sporty, laal", "Classy, bhoora"),
        "jewellery" to of("Khaas dinon ke gehne", "Metal, Purity, Weight, Stone, Size", "Maroon aur sunehra, shahi", "Safed aur sunehra, naram", "Dulhan jaisa royal"),
        "watches" to of("Har din ka saathi", "Dial, Strap, Colour, Water proof, Warranty", "Gehra neela aur tamba, luxury", "Safed, minimal", "Sporty, kaala"),
        "bags" to of("School, office aur safar ke bags", "Size, Material, Pockets, Colour, Warranty", "Chamde jaisa bhoora", "Safar wala, sporty", "Rang birangi, school ke liye"),
        "home_kitchen" to of("Ghar ke dil ke liye", "Size, Material, Capacity, Pieces, Induction", "Garam mitti jaisa rang", "Safed aur hara, saaf", "Modern, bada photo"),
        "furniture" to of("Ghar jaisa aap chahein", "Size, Material, Wood, Colour, Seats, Warranty", "Lakdi jaisa, khula khula", "Hara aur cream, showroom look", "Modern, safed"),
        "hardware" to of("Har kaam ka auzaar", "Size, Brand, Power, Material, Warranty", "Orange aur kaala, mazboot", "Peela, dukaan ke board jaisa", "Saaf list, details upar"),
        "electrical" to of("Lights, wires, fans, switches", "Watt, Size, Length, Colour, Warranty", "Neela aur peela, bright", "Kaala, tech look", "Saaf list, details upar"),
        "plumbing" to of("Pipe, tap aur bathroom ka saman", "Size, Material, Finish, Length, Warranty", "Paani jaisa neela", "Safed, bathroom showroom", "Saaf list, details upar"),
        "sports_toys" to of("Roz khelo, zyada khelo", "Size, Weight, Age, Material, For", "Laal, josh wala", "Bachchon wala rang birangi", "Kaala, gym jaisa"),
        "automobile" to of("Aapki gaadi ke parts", "Fits, Size, Brand, Grade, Warranty", "Kaala aur laal, garage look", "Neela, saaf", "Peela, bold"),
        "agri" to of("Kisan ka bharosemand saathi", "Crop, Season, Covers, Weight, Type", "Khet jaisa hara", "Mitti aur suraj ke rang", "Saaf list, details upar"),
        "pooja" to of("Pooja ka saara saman", "Size, Material, Weight, Contains", "Kesari aur laal, shubh", "Mandir jaisa sunehra", "Diwali wala look"),
        "cleaning" to of("Chamakta ghar, aasaani se", "Quantity, For, Pack, Smell", "Neela aur safed, saaf", "Hara, natural", "Simple aur tez")
    )

    /** Shops where "Veg only" means something to a customer. */
    private val FOOD = setOf("kirana", "bakery_sweets", "dairy", "dry_fruits", "meat_fish", "ice_cream")

    fun forShop(categoryKey: String?): Ideas = BY_CATEGORY[categoryKey] ?: SHOP
    fun showsVegFilter(isShop: Boolean, categoryKey: String?): Boolean = !isShop || categoryKey == null || categoryKey in FOOD
}
