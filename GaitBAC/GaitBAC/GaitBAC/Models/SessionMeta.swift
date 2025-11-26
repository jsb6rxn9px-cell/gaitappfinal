struct SessionMeta: Codable, Identifiable {
    var id: String { session_id }

    // --- champs existants ---
    var participant_id: String
    var sex: String?
    var age_years: String?
    var height_in: String?
    var weight_lb: String?

    var position: PhonePosition
    var condition: Condition

    var bac: Double?
    var bac_method: BACMethod
    var bac_brand_model: String?
    var bac_measured_at: Date?
    var bac_delay_min: Double?
    var notes: String?

    var device_model: String
    var ios_version: String

    var session_id: String
    var sampling_hz_target: Double
    var sampling_hz_measured: Double

    var duration_target_s: Double
    var duration_recorded_s: Double
    var preroll_s: Double
    var orientation_start: String

    // --- NOUVEAUX CHAMPS BAC PREDICT ---
    var bac_estimated_prob: Double? = nil
    var bac_estimated_high: Bool? = nil
    var bac_estimated_threshold: Double? = nil

    // flags QC
    var quality_flags: [String:String] = [:]
}
