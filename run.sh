#!/bin/sh

# OPENROAD_QPA_DEBUG logs every input message and every frame read: it is
# useful when clicks are lost, but it makes the GUI crawl (and fills the log).
# export OPENROAD_QPA_DEBUG=1
# export QT_SCALE_FACTOR=2
# export QT_QPA_PLATFORM=vnc:size=3120x2080

# make openroad
# export OPENROAD_VIEWER_BUNDLE=com.example.OpenRoad.Studio
# export OPENROAD_VIEWER_ABILITY=EntryAbility
# make gui OPENROAD_USE_VIEWER=1 2>&1 | tee ORViewer.log

# make openroad                       # 如已是最新可跳过
# aa force-stop com.openroad.viewer
# make ohos-viewer
# cd ohos/OpenROADViewer && devecocli run --skip-build
# export OPENROAD_QPA_DEBUG=1
# export OPENROAD_VIEWER_BUNDLE=com.example.OpenRoad.Studio
# export OPENROAD_VIEWER_ABILITY=EntryAbility
make gui OPENROAD_USE_VIEWER=1 2>&1 | tee ORViewer.log
