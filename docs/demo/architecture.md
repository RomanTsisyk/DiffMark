# Weather app

This document shows how DiffMark draws **Mermaid** diagrams.

## Request flow

```mermaid
flowchart LR
  A[Forecast screen] --> B{Cached?}
  B -- yes --> C[Show forecast]
  B -- no --> D[Forecast API]
  D --> E[(Cache)]
  E --> C
```

## Refresh

```mermaid
sequenceDiagram
  participant S as Screen
  participant R as Repository
  participant A as API
  S->>R: refresh()
  R->>A: GET /forecast
  A-->>R: 200 OK
  R-->>S: Forecast
```

### Limits

| Setting | Value |
|---|---|
| Cache time | 10 minutes |
| Retries | 2 |

- [x] Cache the last forecast
- [ ] Refresh in the background

## Code

```kotlin
val forecast = repository.refresh("Kraków")
```
