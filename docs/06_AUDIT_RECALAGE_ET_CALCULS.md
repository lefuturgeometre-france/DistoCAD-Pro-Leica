# Audit Technique : Unités, Recalage Helmert & Sensibilité Terrain

Ce document présente l'audit complet de la chaîne de calcul topographique de **DistoCAD Pro** (du BLE matériel jusqu'au moteur Rust `helmert.rs` / `polar.rs` et à l'UI Flutter), les bugs d'unités corrigés, ainsi que des vérifications numériques sur jeux de valeurs synthétiques.

---

## 1. Chaîne complète des unités (BLE → Dart → Rust → SQLite)

| Couche | Fichier(s) | Distance | Angle Horizontal ($Hz$) | Angle Zénithal ($V$) | Orientation ($G_0$) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Leica DISTO X4 + DST 360** | `IMU_P2P` (`3ab1010f`) | — | Radians | Radians ($0$ = zénith, $\pi/2$ = horiz.) | — |
| **Leica DISTO X4 seul** | `IMU_BASIC` (`3ab1010d`) | Mètres (`float32`) | Radians/Degrés | Élévation ($0$ = horiz.) → converti en $V = 90^\circ - \text{incl}$ | — |
| **Drivers natifs** | `LeicaDistoPlugin.kt`, `leica_disto_plugin.cpp` | `slopeDistM` (m) | `hzDeg` (°) | `vDeg` (° zénithal) | — |
| **Service Dart** | `real_disto_service.dart` | `m` | `deg` (`hzRad` = `deg * pi / 180`) | `deg` (`vRad` = `deg * pi / 180`) | — |
| **UI & Paramètres** | `settings_service.dart`, `helmert_resection_dialog.dart` | `m` / `cm` / `mm` | **Grades (`gon`)** par défaut (`deg * 10/9`) ou `°` | **Grades (`gon`)** par défaut ou `°` | `gon` ou `°` |
| **Moteur Rust & SQLite** | `polar.rs`, `helmert.rs`, `auto_match.rs`, `sqlite.rs` | **Mètres (`f64`)** | **Radians (`f64`)** | **Radians (`f64`)** | **Radians (`f64`)** |

### Formules vérifiées dans Rust
- **Polaire → Cartésien (`polar.rs`)** :
  - $G = G_0 + Hz$
  - $D_h = D_i \cdot \sin(V)$
  - $X = X_s + D_h \cdot \sin(G)$
  - $Y = Y_s + D_h \cdot \cos(G)$
  - $Z = Z_s + h_i + D_i \cdot \cos(V) - h_t$
- **Relèvement libre Helmert 2D rigide (`helmert.rs`, sans facteur d'échelle `use_scale = false`)** :
  - Coordonnées locales : $l_x = D_h \cdot \sin(Hz)$, $l_y = D_h \cdot \cos(Hz)$
  - Rotation optimale : $G_0 = \text{atan2}\left(\sum (d k_x \cdot d l_y - d k_y \cdot d l_x),\; \sum (d k_x \cdot d l_x + d k_y \cdot d l_y)\right)$
  - Translation station :
    - $X_s = \overline{k_x} - (\overline{l_x} \cos G_0 + \overline{l_y} \sin G_0)$
    - $Y_s = \overline{k_y} - (-\overline{l_x} \sin G_0 + \overline{l_y} \cos G_0)$
  - Altitude station pondérée par $1 / (D_h^2 + 1)$ :
    - $Z_s = \frac{\sum w_i (Z_i - (h_i + D_{i} \cos V_i - h_{t,i}))}{\sum w_i}$

---

## 2. Anomalies identifiées et corrigées lors de l'audit

1. **Affichage et saisie de `G0` / `Hz` / `V` en degrés malgré le mode `gon` actif (`helmert_resection_dialog.dart`, `menu_stations_view.dart`, `station_selector.dart`)** :
   - Dans le dialogue *Recalage — Station existante (Mode A)*, les champs `Hz` et `V` étaient initialisés en `gon` (`100.000`) mais libellés `(°)`, et les résultats `G0` / `ΔG0` étaient affichés en degrés.
   - Dans *Stations → Déplacer la station* et *Nouvelle station*, le champ `G0` était libellé et lu en `°` même lorsque l'application était configurée en `gon` (saisir `100` en pensant entrer `100 gon` injectait `100°` soit `111.111 gon`).
   - **Correctif** : tous les libellés, saisies et affichages `G0` / `Hz` / `V` respectent désormais `SettingsService.instance.angleUnit` (`gon` ou `°`).
2. **Écrasement possible des angles P2P sur Android (`LeicaDistoPlugin.kt`)** :
   - Lorsque `dst360Attached == true`, une trame `IMU_BASIC_UUID` arrivant au moment de la mesure pouvait écraser `lastVDeg` (et `lastHzDeg` si `dir != 0`) alors que `IMU_P2P_UUID` est la source autoritaire des angles DST 360.
   - **Correctif** : lorsque `dst360Attached == true`, `IMU_BASIC_UUID` ne met à jour que la distance `lastDistM` et ne touche plus à `lastHzDeg` / `lastVDeg`.

---

## 3. Vérifications numériques sur valeurs inventées (`cargo test`)

Les scénarios suivants sont encodés et vérifiés automatiquement dans `rust_core/src/math/helmert.rs` (`test_helmert_roundtrip_2pts_and_arbitrary_g0_hi_ht` et `test_helmert_gon_units_and_sensitivity_1m_vs_10m`).

### Scénario A — Boucle complète `gon → rad` à courte portée (1 m à 3,5 m) avec `hi` et `ht` variables
- **Station vraie** : $S_2 = (1003.240,\; 1004.810,\; 100.320)\text{ m}$, $G_0 = 142.850\text{ gon}$, $h_i = 1.45\text{ m}$.
- **Points de référence** :
  - `R1` : $(1004.240,\; 1004.810,\; 100.500)$, $D_h = 1.000\text{ m}$, $h_t = 1.20\text{ m}$
  - `R2` : $(1003.240,\; 1006.810,\; 101.100)$, $D_h = 2.000\text{ m}$, $h_t = 1.50\text{ m}$
  - `R3` : $(1000.740,\; 1002.310,\; 99.900)$, $D_h = 3.536\text{ m}$, $h_t = 0.00\text{ m}$
- Observations converties en `gon`, arrondies à `0.001 gon` (1 mgon), puis reconverties en radians comme dans l'UI.
- **Résultat** : erreur sur $(X_s, Y_s)$ **< 0.5 mm**, erreur sur $Z_s$ et $G_0$ **< $10^{-9}$** (exact avant arrondi).

### Scénario B — Sensibilité à 1 m : `5 mgon` vs `157 mgon`
- Erreur de `5 mgon` ($7.85 \times 10^{-5}\text{ rad}$) sur une visée à `1.00 m` (géométrie bien répartie) :
  - Déplacement théorique : $1.0\text{ m} \times 7.85 \times 10^{-5} = 0.079\text{ mm}$.
  - Déplacement constaté sur la station : **< 1 mm**.
- Erreur de `157 mgon` ($0.141^\circ = 2.47 \times 10^{-3}\text{ rad}$, valeur de variation de collimation `2c` mesurée sur votre DISTO X4 entre Cible 1 et Cible 2) :
  - À `1.00 m` (bonne géométrie) : déplacement de station **< 5 mm** (`~2.5 mm`).
  - À `10.00 m` : $10.0\text{ m} \times 2.47 \times 10^{-3} = \mathbf{2.47\text{ cm}}$.

### Scénario C — Pourquoi une station peut se déplacer de 10–15 cm tout en gardant les points cohérents entre eux
Si les 3 points de référence sont **presque alignés ou regroupés sur une courte base** (ex. `W1 = (999, 1005)`, `W2 = (1000, 1005)`, `W3 = (1001, 1005)` espacés de `1 m` sur un même mur vu depuis `5 m` de distance) :
- Un simple écart de $\pm 2\text{ cm}$ sur la distance entre `W1` (`+2 cm`) et `W3` (`-2 cm`) incline la droite des repères d'environ `1.27 gon` (`0.02 rad`).
- La rotation rigide autour du centroïde des repères projette la station à $5\text{ m} \times 0.02\text{ rad} \approx \mathbf{10\text{ cm}}$ de sa vraie position !
- **Paradoxe apparent** : dans ce cas, les résidus sur `W1, W2, W3` restent **< 5 mm** et tous les nouveaux points levés depuis cette station restent **parfaitement cohérents entre eux**, car ils subissent tous la même translation/rotation rigide de la station.

---

## 4. Origine probable du décalage permanent de 2–3 cm sur le terrain

Le moteur mathématique (`polar.rs` et `helmert.rs`) étant exact à $< 10^{-9}\text{ m}$, un décalage constant de 2–3 cm provient des facteurs matériels/géométriques suivants :
1. **Collimation horizontale `2c` du DST 360** : votre relevé en double retournement a montré `2c = +38.7 mgon` sur Cible 1 et `-118.6 mgon` sur Cible 2 (`~157 mgon` d'amplitude), ce qui génère **~2.5 cm à 10 m**.
2. **Géométrie des repères** : des repères trop rapprochés ou du même côté du chantier amplifient les millimètres d'erreur en centimètres sur la position de station.
3. **Point de référence de mesure / nivellement P2P** : s'assurer que le DISTO X4 est bien calé sur le point de référence trépied/DST 360 et que la bulle P2P est centrée avant la mise en station.

### Bonnes pratiques recommandées
- Utiliser au minimum **3 repères non alignés** entourant autant que possible la station (angle d'ouverture $> 40\text{ gon}$ entre visées).
- Effectuer un contrôle **Double Retournement** après installation si une précision centimétrique est requise.
