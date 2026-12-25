"""The app's modules, read from the Xcode project and ios/Modules.xcconfig, for the scripts that compile
Swift outside Xcode. A module is a static library target that takes its files from one PAEONIA_*_FILES list."""

import glob
import re


def modules(root):
    """Each module with its name, default actor isolation and files, and whether Xcode gives it the app's string
    symbols, the ones it can depend on first."""
    with open(f"{root}/ios/Modules.xcconfig", encoding="utf-8") as stream:
        lists = dict(re.findall(r"^(PAEONIA_\w+_FILES) = (.*)$", stream.read().replace("\\\n", " "), re.M))
    with open(f"{root}/ios/Paeonia.xcodeproj/project.pbxproj", encoding="utf-8") as stream:
        project = stream.read()
    settings = {name: (files, bool(strings), isolation) for name, files, strings, isolation in re.findall(
        r'/\* Debug configuration for PBXNativeTarget "(\w+)" \*/ = \{(?:(?!\n\t\t\};).)*?'
        r'INCLUDED_SOURCE_FILE_NAMES = "\$\((\w+)\)( \$\(PAEONIA_STRINGS_FILE\))?";(?:(?!\n\t\t\};).)*?SWIFT_DEFAULT_ACTOR_ISOLATION = (\w+);',
        project, re.S)}
    targets = re.search(r"\n\t\t\ttargets = \((.*?)\);", project, re.S)[1]
    return [{"name": name, "isolation": settings[name][2], "strings": settings[name][1],
             "files": sorted(path for pattern in lists[settings[name][0]].split() for path in glob.glob(f"{root}/ios/{pattern}"))}
            for name in re.findall(r"/\* (\w+) \*/", targets) if name in settings]
