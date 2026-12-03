SHELL := /bin/sh
SWIFTC := xcrun swiftc
ARCH := $(shell uname -m)
SWIFTFLAGS := -swift-version 6 -target $(ARCH)-apple-macosx14.0 -parse-as-library
BUILD := .build
APP := $(BUILD)/Slurm Monitor.app
WIDGET := $(APP)/Contents/PlugIns/SlurmWidget.appex
INSTALL := $(HOME)/Applications/Slurm Monitor.app
PANEL_SOURCES := Models.swift ClusterFiles.swift Cards.swift ResourceTrends.swift PanelOverview.swift
APP_SOURCES := $(PANEL_SOURCES) Parser.swift Remote.swift MonitorStore.swift ClusterWorkspace.swift Dashboard.swift ClusterViews.swift LogsPanel.swift SlurmMonitor.swift
WIDGET_SOURCES := $(PANEL_SOURCES) SlurmWidget.swift
MCP_SOURCES := Models.swift ClusterFiles.swift SlurmMCP.swift MCPMain.swift

.PHONY: app install test

app: $(BUILD)/signed

$(BUILD)/signed: $(APP_SOURCES) $(WIDGET_SOURCES) $(MCP_SOURCES) App-Info.plist Widget-Info.plist Widget.entitlements cluster-read.sh LICENSE Makefile
	mkdir -p '$(APP)/Contents/MacOS' '$(APP)/Contents/Resources' '$(APP)/Contents/Helpers' '$(WIDGET)/Contents/MacOS'
	cp App-Info.plist '$(APP)/Contents/Info.plist'
	cp Widget-Info.plist '$(WIDGET)/Contents/Info.plist'
	cp cluster-read.sh '$(APP)/Contents/Resources/cluster-read.sh'
	cp LICENSE '$(APP)/Contents/Resources/LICENSE'
	$(SWIFTC) $(SWIFTFLAGS) -O -o '$(APP)/Contents/MacOS/SlurmMonitor' $(APP_SOURCES)
	$(SWIFTC) $(SWIFTFLAGS) -application-extension -Xlinker -e -Xlinker _NSExtensionMain -O -o '$(WIDGET)/Contents/MacOS/SlurmWidget' $(WIDGET_SOURCES)
	$(SWIFTC) $(SWIFTFLAGS) -O -o '$(APP)/Contents/Helpers/SlurmMCP' $(MCP_SOURCES)
	codesign --force --sign - '$(APP)/Contents/Helpers/SlurmMCP'
	codesign --force --sign - --entitlements Widget.entitlements '$(WIDGET)'
	codesign --force --sign - '$(APP)'
	touch '$@'

install: app
	mkdir -p '$(HOME)/Applications'
	ditto '$(APP)' '$(INSTALL)'
	pluginkit -a '$(INSTALL)/Contents/PlugIns/SlurmWidget.appex'
	open '$(INSTALL)' $(OPEN_ARGS)

test:
	mkdir -p '$(BUILD)'
	$(SWIFTC) $(SWIFTFLAGS) -o '$(BUILD)/parser-tests' Models.swift ClusterFiles.swift Parser.swift SlurmMCP.swift ParserTests.swift
	'$(BUILD)/parser-tests'
	/bin/bash -n cluster-read.sh
	plutil -lint App-Info.plist Widget-Info.plist Widget.entitlements

.PHONY: store-check store-archive store-upload store-listing store-submit
store-check:
	python3 Store/check-assets.py
	sh Store/Tests/check-sharing.sh
	/bin/bash Store/release.sh check

store-archive:
	/bin/bash Store/release.sh archive

store-upload:
	/bin/bash Store/release.sh upload

store-listing:
	python3 Store/check-assets.py
	SUBMIT_REVIEW=0 fastlane deliver --platform osx

store-submit:
	SUBMIT_REVIEW=1 fastlane deliver --platform osx
