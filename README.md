# MDP Quick Look

See your FireAlpaca and MediBang Paint artwork right in Finder. Press Space on any `.mdp` file to preview it, and get real thumbnails instead of blank icons.

Works on macOS 13 and later.

## Getting started

1. Download the zip from the [latest release](https://github.com/areeeeeeeb/mdp-quicklook/releases/latest), unzip it, and drag **MDPQuickLook.app** into your Applications folder.
2. Open it once to set it up, then close it.
3. Select an `.mdp` file in Finder and press Space.

If macOS says it can't verify the app (it isn't notarized by Apple yet), go to **System Settings › Privacy & Security**, scroll down, and click **Open Anyway**. Or run this in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/MDPQuickLook.app
```

To build from source (requires Xcode):

```sh
git clone https://github.com/areeeeeeeb/mdp-quicklook.git
cd mdp-quicklook
make install
```

To uninstall, drag the app to the Trash.

## Troubleshooting

**Nothing happens when I press Space.** Open **System Settings › General › Login Items & Extensions**, click **Quick Look**, and make sure MDPQuickLook is switched on. If that doesn't help, run `qlmanage -r && killall Finder` in Terminal.

**The preview looks blurry.** The file probably uses a feature that isn't supported yet, so the small preview saved inside the file is shown instead. Please [open an issue](https://github.com/areeeeeeeb/mdp-quicklook/issues) and attach the file if you can.

## For developers

The `.mdp` format isn't publicly documented. What's known about it is in [docs/MDP_FORMAT.md](docs/MDP_FORMAT.md). Build commands are listed at the top of the [Makefile](Makefile), and release steps are in [scripts/release.sh](scripts/release.sh). Contributions and sample files are welcome.

## License

[MIT-0](LICENSE).

FireAlpaca and MediBang Paint belong to their respective owners. This project isn't affiliated with either of them.
