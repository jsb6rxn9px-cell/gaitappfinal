import Foundation

extension AppState {

    /// Attache la prédiction de BAC au méta avant l’export.
    /// - Parameters:
    ///   - meta: méta de la session (modifié inout)
    ///   - samples: échantillons bruts de la marche (session complète)
    func attachBACPrediction(to meta: inout SessionMeta,
                             samples: [SensorSample]) {

        // 0) Sécurité : il faut des données
        guard !samples.isEmpty else {
            meta.bac_estimated_prob = nil
            meta.bac_estimated_high = nil
            meta.bac_estimated_threshold = nil
            return
        }

        // 1) Construire le vecteur de features (subset compatible CoreML)
        guard let featureVector = FeatureExtractor.shared
            .makeFeatureVector(from: samples, meta: meta) else {
            // échec feature extraction → on laisse tout à nil
            meta.bac_estimated_prob = nil
            meta.bac_estimated_high = nil
            meta.bac_estimated_threshold = nil
            return
        }

        // 2) Appeler le modèle CoreML
        guard let prediction = BACPredictionService.shared
            .predict(features: featureVector) else {
            meta.bac_estimated_prob = nil
            meta.bac_estimated_high = nil
            meta.bac_estimated_threshold = nil
            return
        }

        // 3) Reporter dans le méta
        meta.bac_estimated_prob = prediction.probAfterDrink
        meta.bac_estimated_threshold = prediction.threshold
        meta.bac_estimated_high = prediction.isHigh
    }
}
