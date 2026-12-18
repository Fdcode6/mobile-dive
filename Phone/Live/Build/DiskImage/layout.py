from pathlib import Path

app = Path(defines["app"])
files = [str(app)]
symlinks = {"Applications": "/Applications"}
icon = str(app / "Contents/Resources/AppIcon.icns")
icon_locations = {app.name: (170, 263), "Applications": (470, 263)}
background = defines["background"]
format = "UDZO"
filesystem = "HFS+"
window_rect = ((230, 175), (640, 400))
icon_size = 112
text_size = 14
default_view = "icon-view"
show_icon_preview = True
