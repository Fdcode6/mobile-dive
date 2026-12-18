# Mobile Dive artwork

The iPhone draws the blue orb with the [Metal shader](../iOS/App/Orb.metal) and SwiftUI. The renderer takes a normalized volume level from the existing call meter. It receives no sound samples, images or identifiers. The animation throttles to 24 frames per second while idle and 30 while listening, and pauses in the background, behind the main sheets and with Reduce Motion enabled.

The small orb samples a drifting volume of blue, aqua and lilac through a clear spherical surface. Diffuse highlights keep it readable at small sizes. It spans about 82 points on the idle screen and 19 points in the active header. During a call, the centered reply and compact controls sit above a light that follows the same normalized peak level.

## VoiceGlowKit

The [embedded rendering sources](../iOS/App/VoiceGlowKit) come from the MIT-licensed VoiceGlowKit by Jakub Antalik, as used in Pal Chat. The iOS app packages its [license](../iOS/App/VoiceGlowKit-LICENSE.txt). The source copy includes the driver, palette types, layer views and Metal shader. The two bundle lookups use the app bundle so Xcode can compile the shaders in place.

[Canopy.swift](../iOS/App/Canopy.swift) drives the mobile preset with a cooler seven-color palette, a limited lower drawing area and a 30 Hz timeline. The [orb driver](../iOS/App/VoiceLight.swift) adapts the same attack and release functions. The existing call supplies every input. This integration needs no additional capture, playback, emotion analysis or network service.

## App artwork

The [renderer](Render.swift) uses the same shader to create the opaque 1024 px app icon and the small transparent Mac dashboard illustration. The [tilted phone](PhoneMark.svg) is the reference for the secondary SwiftUI device mark. It is separate from the app icon.

To refresh the two checked-in images after changing the shader, use a Mac with Metal support from the repository root.

```sh
xcrun swift Phone/Live/Design/Render.swift
```

Rebuild the signed apps after regeneration. The Mac build derives its masked icon from the iPhone icon and bundles the static orb, so the dashboard needs no additional renderer or network access.
