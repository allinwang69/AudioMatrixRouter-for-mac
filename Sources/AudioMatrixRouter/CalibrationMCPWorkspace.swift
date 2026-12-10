import AudioMatrixCore
import Foundation

@MainActor
extension CalibrationMCPController {
    func read(_ args: [String: Any]) throws -> Any {
        let (c, r) = try owners()
        let section = try args.text("section")
        let id = args["id"] as? String
        func page(_ items: [Any]) -> [String: Any] {
            let offset = Int(args.number("offset", 0))
            let limit = Int(args.number("limit", 30))
            return [
                "total": items.count, "offset": offset,
                "items": Array(items.dropFirst(offset).prefix(limit)),
            ]
        }
        func item<T: Encodable>(_ values: [T], key: (T) -> String) throws -> Any {
            if let id {
                guard let found = values.first(where: { key($0) == id }) else {
                    throw CalibrationFailure(L("找不到此 \(section) 身分。", "Matching \(section) item not found."))
                }
                return try MCPJSON.object(found)
            }
            return page(try values.map(MCPJSON.object))
        }
        switch section {
        case "overview":
            let now = Date()
            let activePermission = currentPermission(at: now)
            return [
                "profileID": c.activeProfile.id.uuidString, "profile": c.activeProfile.name,
                "positionID": c.activeProfile.measurementPositionID?.rawValue as Any? ?? NSNull(),
                "microphoneUID": c.activeProfile.measurementInputDeviceUID as Any? ?? NSNull(),
                "microphoneCalibrationID": c.activeMicrophoneCalibrationAsset()?.id.uuidString as Any?
                    ?? NSNull(),
                "routerState": r.state.label, "sampleRate": r.configuration.sampleRate,
                "bufferFrames": r.configuration.bufferFrameSize,
                "masterDB": r.masterAttenuationDB, "measurementBusy": c.isAnyCalibrationActive,
                "targets": try MCPJSON.object(c.workbenchTargets(router: r, allowBassManagedSub: true)),
                "groupID": c.workbenchGroupID?.uuidString as Any? ?? NSNull(),
                "counts": [
                    "sessions": c.workspace.measurementSessions.count,
                    "filters": c.workspace.firFilters.count,
                    "positions": c.workspace.measurementPositions.count,
                ],
                "inputDevices": r.catalog.devices.filter { $0.inputChannelCount > 0 }.map {
                    ["uid": $0.uid, "name": $0.name, "channels": $0.inputChannelCount] as [String: Any]
                },
                "model": [
                    "enabled": enabled,
                    "permissionCurrent": activePermission != nil,
                    "permissionDurationMinutes": permissionDurationMinutes,
                    "permission": activePermission.map {
                        [
                            "expires": $0.expires.ISO8601Format(),
                            "remainingSeconds": max(0, Int(ceil($0.expires.timeIntervalSince(now)))),
                            "durationMinutes": $0.durationMinutes,
                            "maximumSignalDBFS": $0.maximumSignalDBFS,
                            "maximumSubDB": $0.maximumSubDB,
                            "maximumMasterDB": $0.maximumMasterDB,
                        ] as [String: Any]
                    } as Any? ?? NSNull(),
                    "configuredLimits": [
                        "maximumSignalDBFS": maximumSignalDBFS,
                        "maximumSubDB": maximumSubDB,
                        "maximumMasterDB": maximumMasterDB,
                        "permissionDurationMinutes": permissionDurationMinutes,
                    ] as [String: Any],
                    "jobs": jobs.map { ["id": $0.id.uuidString, "state": $0.state, "title": $0.title] },
                ] as [String: Any],
            ]
        case "profiles":
            if id != nil { return try item(c.workspace.profiles) { $0.id.uuidString } }
            return page(
                c.workspace.profiles.map {
                    [
                        "id": $0.id.uuidString, "name": $0.name, "active": $0.id == c.activeProfile.id,
                        "channelCount": $0.channels.count, "assets": $0.assets.count,
                    ]
                })
        case "channels":
            if id != nil { return try item(c.activeProfile.channels) { $0.id } }
            return page(
                c.activeProfile.channels.map {
                    [
                        "id": $0.id, "name": $0.channelName, "role": $0.role?.rawValue as Any? ?? NSNull(),
                        "speakerID": $0.physicalSpeakerID?.rawValue as Any? ?? NSNull(),
                        "included": $0.isIncluded, "trimDB": $0.levelTrimDB, "delayMS": $0.delayMilliseconds,
                        "polarity": $0.invertPolarity,
                        "lowFrequencyAlignmentDB": $0.effectiveLowFrequencyAlignmentDB as Any? ?? NSNull(),
                    ] as [String: Any]
                })
        case "speakers": return try item(c.workspace.physicalSpeakers) { $0.id.rawValue }
        case "positions": return try item(c.workspace.measurementPositions) { $0.id.rawValue }
        case "campaigns":
            return try item(
                c.workspace.multiPositionCaptureCampaigns.filter { $0.profileID == c.activeProfile.id }
            ) { $0.id.uuidString }
        case "sessions":
            let values = scopedSessions(c)
            if let id {
                guard let session = values.first(where: { $0.id.rawValue == id }) else {
                    throw CalibrationFailure(L("此 Profile 沒有該 session。", "Session not found in this Profile."))
                }
                var result: [String: Any] = [
                    "session": try MCPJSON.object(session),
                    "magnitudeEligible": c.drcMagnitudeEligibleMeasurementSessionIDs.contains(session.id),
                    "timingEligible": c.timingPhaseEligibleMeasurementSessionIDs.contains(session.id),
                ]
                if let report = c.rawESSReanalysisReports[session.id] {
                    result["reanalysis"] = try MCPJSON.object(report)
                }
                if let group = ESSRepeatabilityAnalyzer.groupID(for: session),
                    let report = c.rawESSRepeatabilityReports[group]
                {
                    result["repeatability"] = try MCPJSON.object(report)
                }
                if let error = c.rawESSReanalysisErrors[session.id] { result["error"] = error }
                return result
            }
            let eligible = c.drcMagnitudeEligibleMeasurementSessionIDs
            return page(
                values.reversed().map {
                    [
                        "id": $0.id.rawValue, "speakerID": $0.physicalSpeakerID.rawValue,
                        "positionID": $0.measurementPositionID.rawValue,
                        "createdAt": $0.createdAt.ISO8601Format(), "sampleRate": $0.sampleRate,
                        "magnitudeEligible": eligible.contains($0.id),
                        "appliedFIR": $0.appliedFIRFilterID?.rawValue as Any? ?? NSNull(),
                    ] as [String: Any]
                })
        case "groups":
            return try item(
                c.workspace.measurementWorkbenchGroups.filter { $0.profileID == c.activeProfile.id }
            ) { $0.id.uuidString }
        case "filters": return try item(scopedFilters(c)) { $0.id.rawValue }
        case "assets": return try item(c.activeProfile.assets) { $0.id.uuidString }
        case "timing":
            return [
                "status": c.commonTimingStatus, "busy": c.commonTimingBusy,
                "current": c.commonTimingPlanIsCurrent(router: r),
                "plan": try c.activeProfile.commonTimingPlan.map(MCPJSON.object) ?? NSNull(),
                "batch": try c.activeProfile.commonTimingCaptureBatch.map(MCPJSON.object) ?? NSNull(),
            ]
        case "bass": return try MCPJSON.object(r.bassManagementSettings)
        case "loudness":
            return [
                "status": c.loudnessMeasurementPhase.label,
                "points": try MCPJSON.object(c.loudnessMeasurementPoints),
                "report": try c.loudnessMeasurementReport.map(MCPJSON.object) ?? NSNull(),
            ]
        case "jobs":
            if let id {
                guard let job = jobs.first(where: { $0.id.uuidString == id }) else {
                    throw CalibrationFailure(L("找不到此 MCP 工作。", "MCP job not found."))
                }
                var result = try MCPJSON.object(job) as! [String: Any]
                if let parsed = try? JSONSerialization.jsonObject(
                    with: Data(job.result.utf8), options: .fragmentsAllowed)
                {
                    result["result"] = parsed
                }
                return result
            }
            return page(
                try jobs.reversed().map { job -> Any in
                    var brief = job
                    brief.result = String(job.result.prefix(2048))
                    return try MCPJSON.object(brief)
                })
        case "events":
            return try item(Array(events.reversed().filter { $0.id != currentActivityID })) {
                $0.id.uuidString
            }
        case "diagnostics":
            return [
                "rew": c.rewConnectionStatus, "workbench": c.workbenchStatus,
                "level": c.levelCalibrationPhase.label, "sweep": c.sweepCalibrationPhase.label,
                "timing": c.commonTimingStatus, "firAfter": c.firVerificationPhase.label,
                "gateReports": try MCPJSON.object(c.rawESSExitGateReports),
                "soak": r.firPlaybackSoakMonitor.message,
                "stagedBank": try r.controller.stagedFIRPlaybackDeployment.map(MCPJSON.object) ?? NSNull(),
            ]
        default: throw CalibrationFailure(L("未知資料類型。", "Unknown data section."))
        }
    }
    func scopedSessions(_ c: CalibrationWorkspaceStore) -> [MeasurementProvenance] {
        let speakerIDs = Set(c.activeProfile.channels.compactMap(\.physicalSpeakerID))
        let assetIDs = Set(c.activeProfile.assets.map(\.id))
        return c.workspace.measurementSessions.filter {
            speakerIDs.contains($0.physicalSpeakerID) && !$0.rawAssetIDs.isEmpty
                && Set($0.rawAssetIDs).isSubset(of: assetIDs)
        }
    }
    func scopedFilters(_ c: CalibrationWorkspaceStore) -> [FIRFilterProvenance] {
        let speakerIDs = Set(c.activeProfile.channels.compactMap(\.physicalSpeakerID))
        return c.workspace.firFilters.filter { speakerIDs.contains($0.physicalSpeakerID) }
    }
    func channel(_ id: String, _ c: CalibrationWorkspaceStore) throws -> CalibrationChannel {
        guard let channel = c.activeProfile.channels.first(where: { $0.id == id }) else {
            throw CalibrationFailure(L("目前 Profile 沒有指定輸出。", "Specified output not found in the active Profile."))
        }
        return channel
    }
    func target(_ id: String, _ c: CalibrationWorkspaceStore, _ r: RouterStore, bass: Bool = false)
        throws -> LevelCalibrationTarget
    {
        guard
            let target = c.workbenchTargets(router: r, allowBassManagedSub: bass).first(where: {
                $0.channelID == id
            })
        else {
            throw CalibrationFailure(L("指定輸出未指派、未納入校準、角色或 routing 不符。", "Specified output is unassigned, excluded from calibration, or has a mismatched role or routing."))
        }
        return target
    }
    func syncOutputs(_ c: CalibrationWorkspaceStore, _ r: RouterStore) {
        var offset = 0
        var candidates: [CalibrationEndpointCandidate] = []
        for uid in r.configuration.selectedOutputDeviceUIDs {
            guard let device = r.catalog.devices.first(where: { $0.uid == uid }) else { continue }
            for i in 0..<device.outputChannelCount {
                let output = offset + i
                let routed = (0..<r.inputChannelCount).contains { input in
                    let index = output * r.inputChannelCount + input
                    return r.configuration.matrixGains.indices.contains(index)
                        && abs(r.configuration.matrixGains[index]) > 0.001
                }
                candidates.append(
                    .init(
                        endpoint: .init(
                            deviceUID: uid, channel: i + 1, sampleRate: r.configuration.sampleRate),
                        deviceName: device.name, channelName: "Out \(output+1)", isRouted: routed,
                        matrixOutputIndex: output))
            }
            offset += device.outputChannelCount
        }
        c.syncEndpoints(candidates)
    }
    func localFile(_ args: [String: Any], existing: Bool) throws -> URL {
        let path = try args.text("path")
        guard path.hasPrefix("/"), !path.contains("\0") else {
            throw CalibrationFailure(L("請提供本機完整檔案路徑。", "Provide an absolute local file path."))
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if existing {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, (values.fileSize ?? Int.max) < 64 * 1024 * 1024 else {
                throw CalibrationFailure(L("檔案必須為 64 MB 內的一般檔案。", "File must be a regular file under 64 MB."))
            }
        } else if FileManager.default.fileExists(atPath: url.path) {
            throw CalibrationFailure(L("目的檔案已存在。請使用新檔名。", "Destination file already exists. Use a new filename."))
        }
        return url
    }

    func profile(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        let action = try args.text("action")
        let old = c.workspace
        if !["save", "export"].contains(action) { try requirePermission() }
        switch action {
        case "create":
            c.addProfile()
            if let name = args["name"] as? String { c.updateActiveProfile { $0.name = name } }
        case "duplicate":
            c.duplicateActiveProfile()
            if let name = args["name"] as? String { c.updateActiveProfile { $0.name = name } }
        case "select":
            try requirePermission()
            guard let id = UUID(uuidString: try args.text("id")),
                c.workspace.profiles.contains(where: { $0.id == id })
            else { throw CalibrationFailure(L("找不到 Profile。", "Profile not found.")) }
            c.selectProfile(id)
        case "delete":
            try requirePermission()
            guard args.flag("confirm"), c.workspace.profiles.count > 1 else {
                throw CalibrationFailure(L("刪除需 confirm=true，並保留至少一份 Profile。", "Deletion requires confirm=true, and at least one Profile must remain."))
            }
            c.deleteActiveProfile()
        case "import":
            try requirePermission()
            let url = try localFile(args, existing: true)
            let imported = try CalibrationConfigurationStore.decoder.decode(
                CalibrationProfile.self, from: Data(contentsOf: url))
            guard !c.workspace.profiles.contains(where: { $0.id == imported.id }) else {
                throw CalibrationFailure(L("已存在相同 Profile ID，請使用 duplicate。", "A Profile with the same ID already exists. Use duplicate instead."))
            }
            c.mutateWorkspace {
                $0.profiles.append(imported)
                $0.activeProfileID = imported.id
            }
        case "export":
            let url = try localFile(args, existing: false)
            try CalibrationConfigurationStore.encoder.encode(c.activeProfile).write(
                to: url, options: .atomic)
            return [
                "path": url.path, "profileID": c.activeProfile.id.uuidString, "includesAssets": false,
            ]
        case "update":
            try requirePermission()
            if let uid = args["microphoneUID"] as? String,
                !r.catalog.devices.contains(where: { $0.uid == uid && $0.inputChannelCount > 0 })
            {
                throw CalibrationFailure(L("找不到輸入裝置。", "Input device not found."))
            }
            if let raw = args["rewURL"] as? String {
                guard let url = URL(string: raw),
                    ["http", "https"].contains(url.scheme?.lowercased() ?? "")
                else {
                    throw CalibrationFailure(L("REW URL 必須是有效的 http 或 https 網址。", "REW URL must be a valid http or https URL."))
                }
            }
            c.updateActiveProfile { profile in
                if let value = args["name"] as? String { profile.name = value }
                if let value = args["notes"] as? String { profile.notes = value }
                if let value = args["microphoneUID"] as? String {
                    profile.measurementInputDeviceUID = value
                }
                if let value = args["orientation"] as? String {
                    profile.microphoneOrientation = CalibrationMicrophoneOrientation(rawValue: value)
                }
                if let value = args["targetSPL"] as? Double { profile.targetLevelDBSPL = value }
                if let value = args["subProbeDB"] as? Double {
                    profile.lowFrequencyLevelProbeAttenuationDB = value
                }
                if let value = args["rewURL"] as? String { profile.rewAPIBaseURL = value }
            }
        case "sync_outputs": syncOutputs(c, r)
        case "save": break
        default: throw CalibrationFailure(L("未知 Profile 操作。", "Unknown Profile action."))
        }
        try save(c, r, previous: old)
        if old.activeProfileID != c.activeProfile.id {
            drcWorkspace?.resetForProfileChange()
            previews.removeAll()
            previewOrder.removeAll()
            banks.removeAll()
            bankOrder.removeAll()
            revoke()
        }
        return [
            "profileID": c.activeProfile.id.uuidString, "name": c.activeProfile.name, "saved": true,
        ]
    }
    func speaker(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        try requirePermission()
        let id = PhysicalSpeakerID(rawValue: try args.text("id"))
        guard let speaker = c.workspace.physicalSpeakers.first(where: { $0.id == id }),
            c.activeProfile.channels.contains(where: { $0.physicalSpeakerID == id })
        else { throw CalibrationFailure(L("此 Profile 沒有指定喇叭。", "Specified speaker not found in this Profile.")) }
        var binding = speaker.endpointBinding
        if let uid = args["deviceUID"] as? String {
            let channel = Int(args.number("channel", Double(binding?.channel ?? 1)))
            guard let device = r.catalog.devices.first(where: { $0.uid == uid }),
                device.outputChannelCount > 0, (1...device.outputChannelCount).contains(channel)
            else { throw CalibrationFailure(L("輸出端點無效。", "Invalid output endpoint.")) }
            binding = .init(deviceUID: uid, channel: channel)
        } else if let n = args["channel"] as? Int, let b = binding {
            guard let device = r.catalog.devices.first(where: { $0.uid == b.deviceUID }),
                device.outputChannelCount > 0, (1...device.outputChannelCount).contains(n)
            else { throw CalibrationFailure(L("輸出聲道無效。", "Invalid output channel.")) }
            binding = .init(deviceUID: b.deviceUID, channel: n)
        }
        if let binding,
            c.workspace.physicalSpeakers.contains(where: { $0.id != id && $0.endpointBinding == binding })
        {
            throw CalibrationFailure(L("此端點已指派其他喇叭。", "This endpoint is already assigned to another speaker."))
        }
        let old = c.workspace
        c.updatePhysicalSpeaker(id: id) {
            if let name = args["name"] as? String { $0.name = name }
            if let role = args["role"] as? String { $0.role = CalibrationChannelRole(rawValue: role) }
            if let notes = args["notes"] as? String { $0.notes = notes }
            $0.endpointBinding = binding
        }
        try save(c, r, previous: old)
        return try MCPJSON.object(c.workspace.physicalSpeakers.first { $0.id == id }!)
    }
    func position(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        let old = c.workspace
        let action = try args.text("action")
        var id: MeasurementPositionID
        if action == "create" {
            let value = MeasurementPosition(name: args["name"] as? String ?? L("新量測位置", "New Listening Position"))
            id = value.id
            c.mutateWorkspace { $0.measurementPositions.append(value) }
        } else {
            id = .init(rawValue: try args.text("id"))
            guard c.workspace.measurementPositions.contains(where: { $0.id == id }) else {
                throw CalibrationFailure(L("找不到量測位置。", "Listening position not found."))
            }
        }
        if action == "select" {
            try requirePermission()
            c.selectMeasurementPosition(id)
        } else {
            c.updateMeasurementPosition(id: id) { position in
                if let name = args["name"] as? String { position.name = name }
                if let kind = args["kind"] as? String {
                    position.kind = MeasurementPositionKind(rawValue: kind) ?? .secondary
                }
                if args.flag("clearPose") { position.listenerPose = nil }
                if let pose = args["pose"] as? [String: Any] {
                    position.listenerPose = .init(
                        position: .init(
                            x: pose.number("x", 0), y: pose.number("y", 0), z: pose.number("z", 0)),
                        yawDegrees: pose.number("yaw", 0), pitchDegrees: pose.number("pitch", 0),
                        rollDegrees: pose.number("roll", 0))
                }
            }
        }
        try save(c, r, previous: old)
        return ["positionID": id.rawValue, "selected": c.activeProfile.measurementPositionID == id]
    }
    func capturePlan(
        _ campaign: MultiPositionCaptureCampaign, _ c: CalibrationWorkspaceStore, _ r: RouterStore
    ) -> MultiPositionCapturePlan {
        var plan = MultiPositionCapturePlanner.makePlan(
            campaign: campaign, activeProfileID: c.activeProfile.id,
            speakers: c.workspace.physicalSpeakers, positions: c.workspace.measurementPositions,
            sessions: c.workspace.measurementSessions,
            calibrationAssets: c.activeProfile.assets,
            availableRawAssetIDs: c.availableRawMeasurementAssetIDs(),
            reanalysisReports: c.rawESSReanalysisReports)
        if campaign.sampleRate != r.configuration.sampleRate
            || campaign.microphoneInputDeviceUID != c.activeProfile.measurementInputDeviceUID
            || campaign.microphoneCalibrationAssetID != c.activeMicrophoneCalibrationAsset()?.id
            || campaign.microphoneOrientation != c.activeProfile.microphoneOrientation
        {
            plan.issues.append(
                .init(
                    id: "current-settings",
                    message: L("Campaign 與目前取樣率或麥克風條件不同，請先核對並重新綁定。", "Campaign does not match the current sample rate or microphone setup. Verify settings and rebind first."),
                    isBlocking: true
                )
            )
        }
        let available = Set(
            c.workbenchTargets(router: r).compactMap { target in
                c.activeProfile.channels.first { $0.id == target.channelID }?.physicalSpeakerID
            })
        for speaker in campaign.physicalSpeakerIDs where !available.contains(speaker) {
            plan.issues.append(
                .init(
                    id: "routing-" + speaker.rawValue,
                    message: L("Campaign 喇叭未指派或沒有 routing。", "Campaign speaker is unassigned or not routed."),
                    isBlocking: true
                ))
        }
        return plan
    }
    func campaign(_ args: [String: Any]) throws -> Any {
        let (c, r) = try requireProfile(args)
        let action = try args.text("action")
        let old = c.workspace
        let id: UUID
        if action == "create" {
            let ids =
                (args["speakerIDs"] as? [String]
                ?? c.workbenchTargets(router: r).compactMap { target in
                    c.activeProfile.channels.first { $0.id == target.channelID }?.physicalSpeakerID?.rawValue
                }).map { PhysicalSpeakerID(rawValue: $0) }
            guard !ids.isEmpty,
                Set(ids).isSubset(of: Set(c.activeProfile.channels.compactMap(\.physicalSpeakerID)))
            else { throw CalibrationFailure(L("請指定此 Profile 已指派的喇叭。", "Specify speakers assigned to this Profile.")) }
            let rawPreset = args["preset"] as? String ?? "one"
            guard rawPreset == "one" else {
                throw CalibrationFailure(L("公開版本僅開放單點 Campaign（preset = one）。", "The public build enables single-point campaigns only (preset = one)."))
            }
            let preset: MultiPositionCapturePreset = .one
            id = c.addMultiPositionCaptureCampaign(
                preset: preset, physicalSpeakerIDs: ids, sampleRate: r.configuration.sampleRate)
        } else {
            guard let uid = UUID(uuidString: try args.text("id")),
                c.workspace.multiPositionCaptureCampaigns.contains(where: {
                    $0.id == uid && $0.profileID == c.activeProfile.id
                })
            else { throw CalibrationFailure(L("找不到此 Profile 的 Campaign。", "Campaign not found in this Profile.")) }
            id = uid
        }
        if action == "delete" {
            try requirePermission()
            guard args.flag("confirm") else { throw CalibrationFailure(L("刪除需 confirm=true。", "Deletion requires confirm=true.")) }
            c.deleteMultiPositionCaptureCampaign(id: id)
        } else if action != "plan" {
            if let preset = (args["preset"] as? String).flatMap(
                MultiPositionCapturePreset.init(rawValue:))
            {
                guard preset == .one else {
                    throw CalibrationFailure(L("公開版本僅開放單點 Campaign（preset = one）。", "The public build enables single-point campaigns only (preset = one)."))
                }
                c.applyMultiPositionPreset(id: id, preset: preset)
            }
            let speakers = (args["speakerIDs"] as? [String])?.map { PhysicalSpeakerID(rawValue: $0) }
            let positions = (args["positionIDs"] as? [String])?.map {
                MeasurementPositionID(rawValue: $0)
            }
            guard
                speakers.map({
                    Set($0).isSubset(of: Set(c.activeProfile.channels.compactMap(\.physicalSpeakerID)))
                }) ?? true,
                positions.map({ Set($0).isSubset(of: Set(c.workspace.measurementPositions.map(\.id))) })
                    ?? true
            else {
                c.installRestoredWorkspace(old)
                throw CalibrationFailure(L("Campaign 包含未知喇叭或位置。", "Campaign includes an unknown speaker or listening position."))
            }
            c.updateMultiPositionCaptureCampaign(id: id) { value in
                if let name = args["name"] as? String { value.name = name }
                if let speakers { value.physicalSpeakerIDs = speakers }
                if let positions { value.measurementPositionIDs = positions }
                if let main = args["mainPositionID"] as? String {
                    value.mainListeningPositionID = .init(rawValue: main)
                }
                if action == "rebind" {
                    value.sampleRate = r.configuration.sampleRate
                    value.microphoneInputDeviceUID = c.activeProfile.measurementInputDeviceUID ?? ""
                    value.microphoneCalibrationAssetID = c.activeMicrophoneCalibrationAsset()?.id
                    value.microphoneOrientation = c.activeProfile.microphoneOrientation ?? .ninetyDegrees
                }
            }
        }
        try save(c, r, previous: old)
        guard let value = c.workspace.multiPositionCaptureCampaigns.first(where: { $0.id == id }) else {
            return ["deleted": id.uuidString]
        }
        let plan = capturePlan(value, c, r)
        return [
            "campaign": try MCPJSON.object(value),
            "issues": plan.issues.map { ["message": $0.message, "blocking": $0.isBlocking] },
            "cells": plan.cells.map {
                [
                    "speakerID": $0.speakerID.rawValue, "positionID": $0.positionID.rawValue,
                    "status": $0.status.rawValue,
                ]
            },
        ]
    }
    func group(_ args: [String: Any]) throws -> Any {
        let (c, _) = try requireProfile(args)
        if try args.text("action") == "create" {
            c.newWorkbenchGroup()
            if let name = args["name"] as? String, let id = c.workbenchGroupID {
                c.mutateWorkspace {
                    if let i = $0.measurementWorkbenchGroups.firstIndex(where: { $0.id == id }) {
                        $0.measurementWorkbenchGroups[i].name = name
                    }
                }
            }
        } else {
            guard let id = UUID(uuidString: try args.text("id")),
                c.workspace.measurementWorkbenchGroups.contains(where: {
                    $0.id == id && $0.profileID == c.activeProfile.id
                })
            else { throw CalibrationFailure(L("此 Profile 沒有該量測組。", "Measurement group not found in this Profile.")) }
            c.workbenchGroupID = id
        }
        try c.saveNow()
        return ["groupID": c.workbenchGroupID?.uuidString as Any? ?? NSNull()]
    }
}
