package org.sunsetware.phocid.data

import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.Json

/** Shared configuration for the JSON files users import and export. */
@OptIn(ExperimentalSerializationApi::class)
val DataJson = Json {
    ignoreUnknownKeys = true
    explicitNulls = false
    encodeDefaults = true
}
