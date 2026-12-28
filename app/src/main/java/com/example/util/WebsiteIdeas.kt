package com.example.util

/**
 * Ready ideas for the website of every kind of shop, by store category key: what to type for the AI designer, an example
 * line for the banner, and which details customers look for on a product ("RAM", "Size", "Warranty").
 */
object WebsiteIdeas {
    data class Ideas(val looks: List<String>, val line: String, val specs: List<String>)

    private fun of(line: String, specs: String, vararg looks: String) = Ideas(looks.toList(), line, specs.split(",").map { it.trim() })

    val HOTEL = of("Since 1998, tastes like home", "", "Royal, red and gold", "Street food, bold", "Homely, light colours")
    private val SHOP = of("Your neighbourhood shop", "Brand, Size, Colour, Material, Warranty", "Fresh and green", "Simple and fast", "Festive look")

    val BY_CATEGORY: Map<String, Ideas> = mapOf(
        "kirana" to of("The whole month's groceries in one order", "Brand, Weight, Type, Best before", "Green and white, clean", "Yellow, offers at the top", "Simple and fast, small cards"),
        "vegetables_fruits" to of("Fresh from the morning market to your home", "Weight, From, Type", "Fresh green, large photos", "Like a farmer's field", "Light colours, round photos"),
        "bakery_sweets" to of("A cake for every celebration", "Weight, Flavour, Egg or eggless, Serves", "Pink and cream, sweet look", "Royal, chocolate and gold", "Like a children's party"),
        "dairy" to of("Morning milk, right on time", "Fat, Weight, Type, Best before", "Blue and white, cool look", "Fresh village milk", "Simple and clean"),
        "dry_fruits" to of("Dry fruits for home and gifts", "Weight, Grade, From, Pack", "Royal, brown and gold", "Premium, like a gift box", "Light cream, simple"),
        "meat_fish" to of("Today's cut, just as you like it", "Weight, Cut, Cleaned, Pieces", "Red and white, clean", "Black, bold", "Blue like the sea"),
        "ice_cream" to of("The sweet answer to summer", "Flavour, Quantity, Egg or eggless", "Pink, cool and fun", "Bright colours for children", "Blue and white, like ice"),
        "electronics" to of("New gadgets from your own shop", "Model, Display, RAM, Storage, Battery, Colour, Warranty", "Black and blue, tech look", "White, very clean", "Big, bold offers"),
        "stationery" to of("Everything for school and office", "Pages, Size, Class, Subject, Pack", "Blue and yellow, like school", "Colourful, for children", "Simple and clean"),
        "baby_kids" to of("Lovely things for little ones", "Age, Size, Material, Colour, Pack", "Light pink and blue, lovely", "Colourful, like toys", "Soft colours, simple"),
        "pets" to of("Care for your best friend", "For, Age, Weight, Flavour", "Orange, cheerful", "Green, natural look", "Fun look with paw prints"),
        "gifts_flowers" to of("Say it with flowers", "Flowers, Colour, Size, Occasion", "Red roses, romantic", "Light pink, soft", "Royal, like a wedding"),
        "personalised" to of("Your photo, your name", "Size, Material, Frame, Print", "Warm colours, like memories", "Colourful and fun", "White, the photo comes first"),
        "printing" to of("Cards, banners, prints: just as you want", "Size, Paper, Colour, Quantity, Finish", "Purple, creative studio", "Black and yellow, bold", "Clean, like an office"),
        "beauty" to of("Your everyday glow", "Shade, Quantity, Skin type, Brand", "Pink, soft and classy", "Black and gold, luxury", "Natural, light green"),
        "footwear" to of("Your next pair, in your size", "Size, Material, Colour, For", "Black and white, street style", "Sporty, red", "Classy, brown"),
        "jewellery" to of("Jewellery for special days", "Metal, Purity, Weight, Stone, Size", "Maroon and gold, royal", "White and gold, soft", "Royal, bridal look"),
        "watches" to of("A companion for every day", "Dial, Strap, Colour, Water proof, Warranty", "Deep blue and copper, luxury", "White, minimal", "Sporty, black"),
        "bags" to of("Bags for school, office and travel", "Size, Material, Pockets, Colour, Warranty", "Leather brown", "Travel look, sporty", "Colourful, for school"),
        "home_kitchen" to of("For the heart of your home", "Size, Material, Capacity, Pieces, Induction", "Warm earthy colours", "White and green, clean", "Modern, large photo"),
        "furniture" to of("A home just as you want it", "Size, Material, Wood, Colour, Seats, Warranty", "Wood look, open and airy", "Green and cream, showroom look", "Modern, white"),
        "hardware" to of("A tool for every job", "Size, Brand, Power, Material, Warranty", "Orange and black, strong", "Yellow, like a shop board", "Clean list, details at the top"),
        "electrical" to of("Lights, wires, fans, switches", "Watt, Size, Length, Colour, Warranty", "Blue and yellow, bright", "Black, tech look", "Clean list, details at the top"),
        "plumbing" to of("Everything for pipes, taps and bathrooms", "Size, Material, Finish, Length, Warranty", "Blue like water", "White, bathroom showroom", "Clean list, details at the top"),
        "sports_toys" to of("Play daily, play more", "Size, Weight, Age, Material, For", "Red, full of energy", "Bright colours for children", "Black, gym look"),
        "automobile" to of("Parts for your vehicle", "Fits, Size, Brand, Grade, Warranty", "Black and red, garage look", "Blue, clean", "Yellow, bold"),
        "agri" to of("The farmer's trusted partner", "Crop, Season, Covers, Weight, Type", "Green like the fields", "Earth and sun colours", "Clean list, details at the top"),
        "pooja" to of("Everything for your pooja", "Size, Material, Weight, Contains", "Saffron and red, auspicious", "Golden, like a temple", "Diwali look"),
        "cleaning" to of("A shining home, made easy", "Quantity, For, Pack, Smell", "Blue and white, clean", "Green, natural", "Simple and fast")
    )

    /** Shops where "Veg only" means something to a customer. */
    private val FOOD = setOf("kirana", "bakery_sweets", "dairy", "dry_fruits", "meat_fish", "ice_cream")

    fun forShop(categoryKey: String?): Ideas = BY_CATEGORY[categoryKey] ?: SHOP
    fun showsVegFilter(isShop: Boolean, categoryKey: String?): Boolean = !isShop || categoryKey == null || categoryKey in FOOD
}
