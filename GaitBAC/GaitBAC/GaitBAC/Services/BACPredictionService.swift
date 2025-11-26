//
//  BACPredictionService.swift
//  GaitBAC
//
//  Created by Hugo Roy-Poulin on 2025-11-24.
//

//
//  BACPredictionService.swift
//  GaitBAC
//

import Foundation
import CoreML

final class BACPredictionService {

    static let shared = BACPredictionService()

    private let model: MLModel
    /// Seuil de décision (à adapter à ton report JSON, ex: 0.68)
    let decisionThreshold: Double = 0.68

    private init() {
        guard let url = Bundle.main.url(forResource: "GaitBACClassifier",
                                        withExtension: "mlmodelc") else {
            fatalError("GaitBACClassifier.mlmodelc introuvable dans le bundle")
        }
        do {
            self.model = try MLModel(contentsOf: url)
        } catch {
            fatalError("Impossible de charger le modèle CoreML: \(error)")
        }
    }

    /// features: dictionnaire [nomFeature: valeur] où
    /// les clés couvrent FeatureList.all (les autres sont ignorées).
    func predictProbability(features: [String: Double]) throws -> Double {
        var dict: [String: NSNumber] = [:]
        for name in FeatureList.all {
            let v = features[name] ?? .nan
            dict[name] = NSNumber(value: v)
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: dict)
        let output = try model.prediction(from: provider)
        guard let value = output.featureValue(for: "output")?.doubleValue else {
            throw NSError(domain: "BACPredictionService",
                          code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Feature 'output' absente du modèle"])
        }
        return value
    }

    func predictWithFlag(features: [String: Double]) throws -> (prob: Double, isHigh: Bool) {
        let p = try predictProbability(features: features)
        return (p, p >= decisionThreshold)
    }
}

