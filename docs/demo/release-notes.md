# Weather app 2.4

A small release with **offline cache**, a new freezing alert and faster start.

## What is new

| Area | Change | Status |
|---|---|---|
| Forecast | Results are cached for 10 minutes | Done |
| Alerts | Warning when the temperature is 0 °C or lower | Done |
| Start-up | Cold start is 30 % faster | In review |

## How to use the cache

```kotlin
val repository = WeatherRepository(api, clock, maxAge = 10.minutes)
val today = repository.forecast("Kraków")
if (today.isFreezing) showAlert(today)
```

> The cache lives in memory. It is empty after the app restarts.

## Checklist

- [x] Unit tests for the cache
- [x] Dark theme screenshots
- [ ] Translations for the alert text

---

See the [change log](#weather-app-24) for older versions.
