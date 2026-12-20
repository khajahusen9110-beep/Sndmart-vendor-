package com.example.util

/**
 * The price an item is listed at: with sizes / options it is the LOWEST option price (the customer picks an option, and the list shows
 * "from" the lowest), otherwise the price that was typed. Null when there is nothing valid yet.
 */
fun listedPrice(optionPrices: List<Double>, typedPrice: Double?): Double? =
    if (optionPrices.isNotEmpty()) optionPrices.min() else typedPrice
