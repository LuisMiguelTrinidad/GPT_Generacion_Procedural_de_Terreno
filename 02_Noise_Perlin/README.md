# 02_ZIG_Ruidos_pseudoaleatorios

Implementación y benchmark multihilo (con [ForkUnion](https://github.com/ashvardanian/ForkUnion)) de ruido Perlin en Zig, con múltiples variantes de optimización (`O1` a `O5`) y exportación de imágenes compuestas.

## Requisitos

- Zig `0.17`
- CPU con SIMD para modos vectoriales (`O4`, `O5`): AVX2/AVX512BW en `x86_64` o NEON en `aarch64`

## Instalación y ejecución básica

Desde esta carpeta:

```bash
zig build --release=fast
./zig-out/bin/perlin O5
```

Por defecto utiliza todos los hilos lógicos detectados por ForkUnion. Opcionalmente se puede indicar el número de hilos:

```bash
./zig-out/bin/perlin O5 1
zig build --release=fast run -- O4
```

## Qué hace cada modo (`O1`...`O5`)

- `O1`: variante base con hash custom.
- `O2`: pseudotiling/indexación optimizada, caché de valores y mejor localidad.
- `O3`: versión `f32` con estructura LICM.
- `O4`: versión SIMD en `f32` basada en la estructura de `O3`.
- `O5`: versión SIMD en punto fijo `i16` (FPA) con cache intermedia.

El backend SIMD se resuelve en `core/arch_caps.zig` con prioridad `AVX512BW -> AVX2 -> NEON -> scalar` (según target y CPU features). Los modos vectoriales `O4` (`f32`) y `O5` (`i16`) usan ese despacho a través de `core/math.zig`.

> Nota: Los nombres `O1..O5` son etiquetas de variante del algoritmo, no equivalen directamente a flags de optimización del compilador Zig.

## Arquitectura del proyecto

```text
src/
  main.zig                 # CLI: valida args (<modo> [hilos]) y delega en benchmark/runner
  benchmark/
    config.zig             # Parámetros de benchmark (seed, chunk, escala, etc.)
    runner.zig             # Pipeline genérico multihilo con ForkUnion (forSlices / forNDynamic)
    report.zig             # Cálculo e impresión de métricas (puntos/ciclo y puntos/s)
    image.zig              # Composición de mosaico, conversión f32/i16->u8 y PNG (zigimg)

  core/
    arch_caps.zig          # Detección de arquitectura/capacidades SIMD
    cycle_counter.zig      # Lectura de ciclos de CPU
    forkunion.zig          # Wrapper Zig 0.17 sobre la ABI C de ForkUnion
    hash.zig               # Hash custom para gradientes
    math.zig               # Utilidades matemáticas y SIMD f32/i16 (Q0.15) + caché
    table.zig              # Tablas de gradientes f32 (AoS/SoA) e i16 (SoA)

  noise/perlin/
    01_baseline.zig
    02_tiling.zig
    03_licm.zig
    04_simd.zig
    05_fpa.zig
    registry.zig           # Mapeo O1..O5 -> implementación + metadatos
```

### Flujo de ejecución (alto nivel)

1. `main.zig` valida argumentos (`O1..O5` y `[hilos]` opcional) y delega en `benchmark/runner.zig`.
2. `runner.zig` descubre la topología con `forkunion.Topology`, crea el `forkunion.Pool` con todos los hilos lógicos (o los solicitados), reserva buffers por hilo sin false sharing, calibra el número de chunks por celda con un warmup de ~30 ms y ejecuta dos pasadas: promedio limpio (sin `rdtsc` por chunk, repartido en macro-lotes dinámicos con `forNDynamic`) y mejor chunk individual.
3. `report.zig` imprime las tablas comparativas (promedio global en paralelo y mejor chunk individual en `puntos/ciclo` y `puntos/s`).
4. `benchmark/image.zig` construye la imagen compuesta y la guarda como PNG en `output/`.

## Salida

Cada ejecución genera:

- Resumen de rendimiento en consola (`puntos/ciclo` y `puntos/s`, promedio y mejor chunk)
- Imagen en `output/perlin_composite_*_zig_<modo>.png`

## Limitaciones y restricciones actuales

Estas restricciones salen del código actual de las variantes (`O1..O5`) y del pipeline de benchmark.

### Restricciones obligatorias

- `SCALE` debe ser **potencia de 2** y `> 0`.
  - Se usa `@ctz(SCALE)` y máscara `SCALE - 1` para indexación modular (`idx & (SCALE - 1)`).
  - Si no es potencia de 2, la indexación de tiles/celdas deja de ser correcta.
- En modos vectoriales, `min(CHUNK_SIZE, SCALE)` debe ser múltiplo del ancho vectorial.
  - `O4` (`f32`): múltiplo de `LANES` (**8 con AVX2**, **16 con AVX512BW**, **4 con NEON**).
  - `O5` (`i16`): múltiplo de `LANES` (**16 con AVX2**, **32 con AVX512BW**, **8 con NEON**).
  - Si no se cumple, falla la validación de `comptime` en la inicialización de caché/configuración.
- Validaciones en `comptime` por modo:
  - `O1`, `O2`, `O3`: validan potencia de 2 en `SCALE`.
  - `O4` y `O5`: validan potencia de 2 en `SCALE` y múltiplo de ancho vectorial en `min(CHUNK_SIZE, SCALE)`.
- El modo `O5` (`i16`) requiere backend SIMD válido para su ancho vectorial.
- La alineación requerida por cada modo debe respetarse.
  - Se obtiene vía `registry.get_mode_spec(...).required_alignment` y se valida como potencia de 2.
  - El código ya reserva buffers por hilo con esa alineación (`alignedAlloc`).

### Restricciones prácticas/recomendadas
- Para benchmark estable, usa `CHUNK_SIZE` y `SCALE` como potencias de 2 y, preferiblemente, iguales (por ejemplo `256/256`, como en `config.zig`).
- En `i16` (`O5`), mantener `SCALE <= 32768` evita problemas con la representación Q0.15 al precalcular `cached_values`.
- Si quieres portabilidad en targets sin backend SIMD válido para `i16`, usa `O1`–`O4`.
