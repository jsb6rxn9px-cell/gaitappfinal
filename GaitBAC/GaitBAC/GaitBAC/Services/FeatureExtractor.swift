//
//  FeatureExtractor.swift
//  GaitBAC
//
//  Created by Hugo Roy-Poulin on 2025-11-24.
//

//
//  FeatureExtractor.swift
//  GaitBAC
//

import Foundation

// MARK: - Utilitaires

fileprivate func nanmean(_ x: [Double]) -> Double {
    let vals = x.filter { $0.isFinite }
    guard !vals.isEmpty else { return .nan }
    return vals.reduce(0, +) / Double(vals.count)
}

fileprivate func nanstd(_ x: [Double]) -> Double {
    let vals = x.filter { $0.isFinite }
    guard vals.count > 1 else { return .nan }
    let m = nanmean(vals)
    let v = vals.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(vals.count)
    return sqrt(v)
}

fileprivate func robustMAD(_ x: [Double]) -> Double {
    let vals = x.filter { $0.isFinite }
    guard !vals.isEmpty else { return .nan }
    let med = vals.sorted()[vals.count / 2]
    let dev = vals.map { abs($0 - med) }.sorted()
    let medDev = dev[dev.count / 2]
    // même constante que Python
    return 1.4826 * medDev
}

fileprivate func coeffVar(_ x: [Double]) -> Double {
    let m = nanmean(x)
    let s = nanstd(x)
    guard m.isFinite && m != 0 else { return .nan }
    return s / m
}

fileprivate func zeroCrossRate(_ x: [Double], fs: Double) -> Double {
    guard x.count >= 2, fs.isFinite, fs > 0 else { return .nan }
    var zc = 0
    for i in 1..<x.count {
        if (x[i] >= 0 && x[i - 1] < 0) || (x[i] < 0 && x[i - 1] >= 0) {
            zc += 1
        }
    }
    return Double(zc) / (Double(x.count) / fs)
}

// Pearson corr(x,y)
fileprivate func corr(_ x: [Double], _ y: [Double]) -> Double {
    let n = min(x.count, y.count)
    guard n >= 2 else { return .nan }
    var xs: [Double] = []
    var ys: [Double] = []
    xs.reserveCapacity(n)
    ys.reserveCapacity(n)
    for i in 0..<n {
        let xi = x[i]
        let yi = y[i]
        if xi.isFinite && yi.isFinite {
            xs.append(xi)
            ys.append(yi)
        }
    }
    guard xs.count >= 2 else { return .nan }
    let mx = nanmean(xs)
    let my = nanmean(ys)
    var num = 0.0
    var vx = 0.0
    var vy = 0.0
    for i in 0..<xs.count {
        let dx = xs[i] - mx
        let dy = ys[i] - my
        num += dx * dy
        vx += dx * dx
        vy += dy * dy
    }
    let den = sqrt(vx * vy) + 1e-12
    return num / den
}

// Spectral entropy
fileprivate func spectralEntropy(_ psd: [Double]) -> Double {
    let p = psd.filter { $0.isFinite && $0 > 0 }
    guard !p.isEmpty else { return .nan }
    let s = p.reduce(0, +)
    guard s > 0 else { return .nan }
    let norm = p.map { $0 / s }
    var h = 0.0
    for v in norm {
        h -= v * log(v + 1e-12)
    }
    return h
}

// Welch PSD (simplifiée)
fileprivate func welchPSD(signal: [Double], fs: Double, nperseg: Int) -> ([Double], [Double]) {
    let x = signal
    let N = x.count
    guard N > 0, fs > 0 else { return ([], []) }
    let segLen = min(max(16, nperseg), N)
    let step = segLen / 2
    if step <= 0 { return ([], []) }
    var psdAcc: [Double]? = nil
    var nSeg = 0

    var freqs: [Double] = []

    var i = 0
    while i + segLen <= N {
        let seg = Array(x[i..<i+segLen])
        // fenêtre Hanning
        var window = [Double](repeating: 0, count: segLen)
        for k in 0..<segLen {
            window[k] = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(k) / Double(segLen - 1))
        }
        var segWin = [Double](repeating: 0, count: segLen)
        for k in 0..<segLen {
            segWin[k] = seg[k] * window[k]
        }
        // FFT naïve via DFT (pas ultra perf, mais suffisant pour ~2k samples)
        let K = segLen / 2 + 1
        var localPSD = [Double](repeating: 0, count: K)
        for f in 0..<K {
            var re = 0.0
            var im = 0.0
            let w = 2.0 * Double.pi * Double(f) / Double(segLen)
            for n in 0..<segLen {
                let phi = -w * Double(n)
                re += segWin[n] * cos(phi)
                im += segWin[n] * sin(phi)
            }
            let mag2 = (re * re + im * im)
            localPSD[f] = mag2 / (Double(segLen) * fs)
        }
        if psdAcc == nil {
            psdAcc = localPSD
        } else {
            for k in 0..<localPSD.count {
                psdAcc![k] += localPSD[k]
            }
        }
        nSeg += 1
        i += step
    }

    guard let acc = psdAcc, nSeg > 0 else { return ([], []) }
    let psd = acc.map { $0 / Double(nSeg) }
    let df = fs / Double(2 * (psd.count - 1))
    freqs = (0..<psd.count).map { Double($0) * df }
    return (freqs, psd)
}

// Bandpower ratios
fileprivate func bandpowerRatios(freqs: [Double], psd: [Double], bands: [(String, Double, Double)]) -> [String: Double] {
    guard freqs.count == psd.count, !freqs.isEmpty else {
        var out: [String: Double] = [:]
        for (name, _, _) in bands {
            out["bp_ratio_\(name)"] = .nan
        }
        return out
    }
    // intégrale totale
    var total = 0.0
    for i in 1..<freqs.count {
        let dx = freqs[i] - freqs[i - 1]
        total += 0.5 * (psd[i] + psd[i - 1]) * dx
    }
    guard total > 0 else {
        var out: [String: Double] = [:]
        for (name, _, _) in bands {
            out["bp_ratio_\(name)"] = .nan
        }
        return out
    }

    var out: [String: Double] = [:]
    for (name, fLow, fHigh) in bands {
        var sum = 0.0
        for i in 1..<freqs.count {
            let f1 = freqs[i - 1]
            let f2 = freqs[i]
            if f2 < fLow || f1 > fHigh { continue }
            let dx = f2 - f1
            sum += 0.5 * (psd[i] + psd[i - 1]) * dx
        }
        out["bp_ratio_\(name)"] = sum / (total + 1e-12)
    }
    return out
}

// SPARC
fileprivate func computeSPARC(signal: [Double], fs: Double, fmax: Double = 10.0, df: Double = 0.05) -> Double {
    guard signal.count >= 32, fs > 0 else { return .nan }
    let (freqs, psd) = welchPSD(signal: signal, fs: fs, nperseg: min(1024, signal.count))
    guard !freqs.isEmpty else { return .nan }

    var f: [Double] = []
    var p: [Double] = []
    for (fi, pi) in zip(freqs, psd) {
        if fi > 0 && fi <= fmax {
            f.append(fi)
            p.append(pi)
        }
    }
    guard f.count >= 2 else { return .nan }
    let pMax = p.max() ?? 0
    guard pMax > 0 else { return .nan }
    let pn = p.map { $0 / pMax }

    let newF = stride(from: f.first!, through: f.last!, by: df).map { $0 }
    var newP = [Double](repeating: 0, count: newF.count)
    // interpolation linéaire grossière
    for i in 0..<newF.count {
        let x = newF[i]
        if x <= f.first! {
            newP[i] = pn.first!
        } else if x >= f.last! {
            newP[i] = pn.last!
        } else {
            // cherche l'intervalle adéquat
            var j = 1
            while j < f.count && f[j] < x { j += 1 }
            let x1 = f[j - 1], x2 = f[j]
            let y1 = pn[j - 1], y2 = pn[j]
            let t = (x - x1) / (x2 - x1 + 1e-12)
            newP[i] = y1 + t * (y2 - y1)
        }
    }

    var sumArc = 0.0
    for i in 1..<newF.count {
        let dx = newF[i] - newF[i - 1]
        let dy = newP[i] - newP[i - 1]
        sumArc += sqrt(dx * dx + dy * dy)
    }
    return -sumArc
}

// SampEn
fileprivate func sampleEntropy(_ x: [Double], m: Int = 2, r: Double = 0.2) -> Double {
    let vals = x.filter { $0.isFinite }
    let n = vals.count
    if n < m + 2 { return .nan }
    let sd = nanstd(vals)
    if !sd.isFinite || sd == 0 { return .nan }
    let eps = r * sd

    func phi(_ M: Int) -> Double {
        var count = 0
        var total = 0
        let maxI = n - M
        if maxI <= 0 { return 0 }
        for i in 0..<maxI {
            for j in (i+1)...maxI {
                var ok = true
                for k in 0..<M {
                    if abs(vals[i + k] - vals[j + k]) > eps {
                        ok = false
                        break
                    }
                }
                if ok { count += 1 }
            }
            total += (maxI - i)
        }
        return Double(count) / (Double(total) + 1e-12)
    }

    let B = phi(m)
    let A = phi(m + 1)
    if A <= 0 || B <= 0 { return .nan }
    return -log(A / B)
}

// DFA
fileprivate func dfaAlpha(_ x: [Double], minScale: Int = 4, maxScale: Int? = nil, nScales: Int = 10) -> Double {
    let vals = x.filter { $0.isFinite }
    let n = vals.count
    if n < 20 { return .nan }
    let mean = nanmean(vals)
    var y = [Double](repeating: 0, count: n)
    var acc = 0.0
    for i in 0..<n {
        acc += vals[i] - mean
        y[i] = acc
    }

    let maxS = maxScale ?? (n / 4)
    if maxS <= minScale { return .nan }

    // logspace entre minScale et maxS
    let logMin = log10(Double(minScale))
    let logMax = log10(Double(maxS))
    var scales: [Int] = []
    for i in 0..<nScales {
        let t = Double(i) / Double(max(1, nScales - 1))
        let s = pow(10.0, logMin + t * (logMax - logMin))
        let si = max(2, Int(round(s)))
        if !scales.contains(si) { scales.append(si) }
    }
    scales.sort()

    var Fs: [(Double, Double)] = []

    for s in scales {
        let segLen = s
        let nSeg = n / segLen
        if nSeg < 2 { continue }
        var rmsVals: [Double] = []
        for k in 0..<nSeg {
            let start = k * segLen
            let end = start + segLen
            let seg = Array(y[start..<end])
            let t = (0..<segLen).map { Double($0) }
            // fit linéaire
            let nD = Double(segLen)
            var sumT = 0.0, sumY = 0.0, sumTT = 0.0, sumTY = 0.0
            for i in 0..<segLen {
                let ti = t[i], yi = seg[i]
                sumT += ti; sumY += yi; sumTT += ti*ti; sumTY += ti*yi
            }
            let denom = nD*sumTT - sumT*sumT + 1e-12
            let a = (nD*sumTY - sumT*sumY) / denom
            let b = (sumY - a*sumT) / nD
            var detrended = [Double](repeating: 0, count: segLen)
            for i in 0..<segLen {
                detrended[i] = seg[i] - (a*Double(i) + b)
            }
            let rms = sqrt(detrended.reduce(0) { $0 + $1*$1 } / nD)
            rmsVals.append(rms)
        }
        guard !rmsVals.isEmpty else { continue }
        let F = rmsVals.reduce(0, +) / Double(rmsVals.count)
        Fs.append((Double(s), F))
    }

    if Fs.count < 2 { return .nan }
    let logS = Fs.map { log($0.0) }
    let logF = Fs.map { log($0.1 + 1e-12) }
    let nF = Double(Fs.count)
    var sumX = 0.0, sumY = 0.0, sumXX = 0.0, sumXY = 0.0
    for i in 0..<Fs.count {
        let x = logS[i]
        let y = logF[i]
        sumX += x; sumY += y; sumXX += x*x; sumXY += x*y
    }
    let denom = nF*sumXX - sumX*sumX + 1e-12
    let alpha = (nF*sumXY - sumX*sumY) / denom
    return alpha
}

// Lyapunov stride variability (comme stride_to_stride_variability_autocorr)
fileprivate func strideToStrideAutocorr(_ x: [Double], fs: Double, stepFreqHz: Double) -> Double {
    let n = x.count
    if n < 10 || stepFreqHz <= 0 || fs <= 0 { return .nan }
    let strideFreq = stepFreqHz / 2.0
    if strideFreq <= 0 { return .nan }
    let lag = Int(round(fs / strideFreq))
    if lag <= 0 || lag >= n { return .nan }
    let mean = nanmean(x)
    let vals = x.map { $0 - mean }
    let variance = nanvar(vals: vals)
    if variance < 1e-12 { return .nan }
    var num = 0.0
    for i in 0..<(n - lag) {
        num += vals[i] * vals[i + lag]
    }
    let den = Double(n - lag)*variance + 1e-12
    let rho = num / den
    return 1.0 - rho
}

fileprivate func nanvar(vals: [Double]) -> Double {
    let v = vals.filter { $0.isFinite }
    guard v.count > 1 else { return .nan }
    let m = v.reduce(0, +) / Double(v.count)
    let varSum = v.reduce(0) { $0 + ($1 - m)*($1 - m) } / Double(v.count)
    return varSum
}

// Gait symmetry features from step times
fileprivate func gaitSymmetryFeatures(stepTimes: [Double]) -> (Double, Double) {
    let st = stepTimes.filter { $0.isFinite && $0 > 0 }
    if st.count < 3 { return (.nan, .nan) }
    var sym: [Double] = []
    for i in 0..<(st.count - 1) {
        let num = abs(st[i] - st[i + 1])
        let den = st[i] + st[i + 1] + 1e-12
        sym.append(num / den)
    }
    return (nanmean(sym), nanstd(sym))
}

// HR_V
fileprivate func harmonicRatio(from freqs: [Double], psd: [Double], f0: Double, nHarm: Int = 10, band: Double = 0.15) -> Double {
    guard !freqs.isEmpty, f0.isFinite, f0 > 0 else { return .nan }

    func bandPower(center: Double) -> Double {
        let lo = max(0.0, center * (1.0 - band))
        let hi = center * (1.0 + band)
        var sum = 0.0
        for i in 1..<freqs.count {
            let f1 = freqs[i - 1]
            let f2 = freqs[i]
            if f2 < lo || f1 > hi { continue }
            let dx = f2 - f1
            sum += 0.5 * (psd[i] + psd[i - 1]) * dx
        }
        return sum
    }

    var evens = 0.0
    var odds = 0.0
    for k in 1...(nHarm / 2) {
        evens += bandPower(center: 2.0 * Double(k) * f0)
    }
    for k in 1...((nHarm + 1) / 2) {
        odds  += bandPower(center: (2.0 * Double(k) - 1.0) * f0)
    }
    return evens / (odds + 1e-12)
}

// Autocorr gait features (acorr_aV_step, acorr_aV_stride, gait_stability_index)
fileprivate func autocorrGaitFeatures(sig: [Double], fs: Double, isi: [Double]) -> (Double, Double, Double) {
    let x = sig.filter { $0.isFinite }
    guard x.count >= 32, fs > 0 else { return (.nan, .nan, .nan) }
    let isiGood = isi.filter { $0.isFinite && $0 > 0 }
    guard !isiGood.isEmpty else { return (.nan, .nan, .nan) }

    let meanIsi = nanmean(isiGood)
    guard meanIsi > 0 else { return (.nan, .nan, .nan) }

    let xc = x.map { $0 - nanmean(x) }
    let varX = nanvar(vals: xc)
    if varX < 1e-12 { return (.nan, .nan, .nan) }

    let n = xc.count
    var full = [Double](repeating: 0, count: 2*n - 1)
    // auto-corr non normalisée
    for lag in 0..<n {
        var sum = 0.0
        for i in 0..<(n - lag) {
            sum += xc[i] * xc[i + lag]
        }
        full[n - 1 + lag] = sum
        if lag > 0 {
            full[n - 1 - lag] = sum
        }
    }
    let mid = n - 1
    var acf = [Double](repeating: 0, count: n)
    let c0 = full[mid]
    for k in 0..<n {
        acf[k] = full[mid + k] / (c0 + 1e-12)
    }

    let lagStep = Int(round(meanIsi * fs))
    let lagStride = Int(round(2.0 * meanIsi * fs))
    if lagStep >= acf.count || lagStride >= acf.count { return (.nan, .nan, .nan) }

    let acStep = acf[lagStep]
    let acStride = acf[lagStride]
    let gsi = 1.0 - acStride
    return (acStep, acStride, gsi)
}

// Step timing stats
fileprivate func stepTimeStats(peaks: [Int], fs: Double) -> (Double, Double, Double) {
    guard peaks.count >= 3, fs > 0 else { return (.nan, .nan, .nan) }
    var isi: [Double] = []
    for i in 1..<peaks.count {
        isi.append(Double(peaks[i] - peaks[i - 1]) / fs)
    }
    guard !isi.isEmpty else { return (.nan, .nan, .nan) }
    let mean = nanmean(isi)
    let std = nanstd(isi)
    var reg: Double = .nan
    if isi.count > 2 {
        let x = Array(isi[0..<(isi.count - 1)])
        let y = Array(isi[1..<isi.count])
        reg = corr(x, y)
    }
    return (mean, std, reg)
}

fileprivate func stepTimeCV(peaks: [Int], fs: Double) -> Double {
    guard peaks.count >= 3, fs > 0 else { return .nan }
    var isi: [Double] = []
    for i in 1..<peaks.count {
        isi.append(Double(peaks[i] - peaks[i - 1]) / fs)
    }
    return coeffVar(isi)
}

// Stride time + asymmetry
fileprivate func strideTimeFeatures(peaks: [Int], fs: Double) -> (Double, Double, Double, Double) {
    guard peaks.count >= 4, fs > 0 else { return (.nan, .nan, .nan, .nan) }
    var isi: [Double] = []
    for i in 1..<peaks.count {
        isi.append(Double(peaks[i] - peaks[i - 1]) / fs)
    }
    if isi.count < 3 { return (.nan, .nan, .nan, .nan) }
    var strides: [Double] = []
    var i = 0
    while i + 1 < isi.count {
        strides.append(isi[i] + isi[i + 1])
        i += 2
    }
    let strideMean = nanmean(strides)
    let strideStd = nanstd(strides)
    let strideCV = coeffVar(strides)

    let evenIsi = stride(from: 0, to: isi.count, by: 2).map { isi[$0] }
    let oddIsi  = stride(from: 1, to: isi.count, by: 2).map { isi[$0] }
    var asym: Double = .nan
    if !evenIsi.isEmpty, !oddIsi.isEmpty {
        let mE = nanmean(evenIsi)
        let mO = nanmean(oddIsi)
        let denom = (mE + mO)/2.0 + 1e-12
        asym = abs(mE - mO) / denom
    }
    return (strideMean, strideStd, strideCV, asym)
}

// Step detection (simplifié, mais suivant la même idée : filtrage + pics)
fileprivate struct StepDetectParams {
    var minDistS: Double = 0.30
    var isiRange: (Double, Double) = (0.35, 1.20)
}

fileprivate func detectSteps(aV: [Double], fs: Double, params: StepDetectParams) -> ([Int], [Double], [Double]) {
    let N = aV.count
    if N == 0 || fs <= 0 { return ([], [], []) }

    // filtrage passe-bande approximatif 0.5–10 Hz : ici on applique un high-pass + low-pass simple
    let filtered = aV // simplification : tu pourras ajouter un vrai band-pass IIR si tu veux

    // on ignore 2s au début et 1s à la fin (comme trim_lead/tail)
    let lead = Int(max(0, round(2.0 * fs)))
    let tail = Int(max(0, round(1.0 * fs)))
    let i0 = min(N, lead)
    let i1 = max(0, N - tail)
    if i1 - i0 < 5 { return ([], filtered, []) }

    let maskRange = i0..<i1
    let y = Array(filtered[maskRange])
    if y.isEmpty { return ([], filtered, []) }

    let med = nanmedian(y)
    let mad = medianAbsoluteDeviation(y, med: med) + 1e-12
    let prom = max(0.15, 0.30 * 1.4826 * mad)
    let distSamples = max(1, Int(round(params.minDistS * fs)))

    // detection de pics locaux (> prom au-dessus du médian)
    var peaks: [Int] = []
    for i in 1..<(y.count - 1) {
        if y[i] > y[i - 1], y[i] > y[i + 1], y[i] > med + prom {
            if let last = peaks.last {
                if i - last < distSamples { continue }
            }
            peaks.append(i)
        }
    }
    // re-shift sur indices globaux
    peaks = peaks.map { $0 + i0 }

    // nettoyer les ISI
    var isi: [Double] = []
    var cleaned: [Int] = []
    if peaks.count >= 2 {
        cleaned.append(peaks[0])
        for k in 1..<peaks.count {
            let dt = Double(peaks[k] - peaks[k - 1]) / fs
            if dt >= params.isiRange.0 && dt <= params.isiRange.1 {
                cleaned.append(peaks[k])
                isi.append(dt)
            }
        }
    }

    return (cleaned, filtered, isi)
}

fileprivate func nanmedian(_ x: [Double]) -> Double {
    let vals = x.filter { $0.isFinite }
    guard !vals.isEmpty else { return .nan }
    let s = vals.sorted()
    let mid = s.count / 2
    if s.count % 2 == 1 {
        return s[mid]
    } else {
        return 0.5*(s[mid - 1] + s[mid])
    }
}

fileprivate func medianAbsoluteDeviation(_ x: [Double], med: Double? = nil) -> Double {
    let vals = x.filter { $0.isFinite }
    guard !vals.isEmpty else { return .nan }
    let m = med ?? nanmedian(vals)
    let dev = vals.map { abs($0 - m) }.sorted()
    return dev[dev.count / 2]
}

// rotation ax,ay,az -> (aV, aAP, aML)
fileprivate func buildRotation(ax: [Double], ay: [Double], az: [Double]) -> [[Double]] {
    let n = min(ax.count, min(ay.count, az.count))
    guard n >= 32 else { return [[0,0,1], [1,0,0], [0,1,0]] }

    var A: [[Double]] = []
    for i in 0..<n {
        A.append([ax[i], ay[i], az[i]])
    }
    // vecteur gravité approx = -mean(A)
    var g = [0.0, 0.0, 0.0]
    for v in A {
        g[0] += v[0]; g[1] += v[1]; g[2] += v[2]
    }
    g[0] /= Double(n); g[1] /= Double(n); g[2] /= Double(n)
    g = [-g[0], -g[1], -g[2]]
    let normG = sqrt(g[0]*g[0] + g[1]*g[1] + g[2]*g[2])
    let V: [Double]
    if !normG.isFinite || normG < 1e-6 {
        V = [0,0,1]
    } else {
        V = [g[0]/normG, g[1]/normG, g[2]/normG]
    }
    // projeter sur plan horizontal
    // AP ~ moyenne horizontale
    var APraw = [0.0, 0.0, 0.0]
    for v in A {
        // projection v - (v·V)V
        let dot = v[0]*V[0] + v[1]*V[1] + v[2]*V[2]
        let vh = [v[0] - dot*V[0], v[1] - dot*V[1], v[2] - dot*V[2]]
        APraw[0] += vh[0]; APraw[1] += vh[1]; APraw[2] += vh[2]
    }
    let normAP = sqrt(APraw[0]*APraw[0] + APraw[1]*APraw[1] + APraw[2]*APraw[2])
    let AP: [Double]
    if normAP < 1e-6 {
        AP = [1,0,0]
    } else {
        AP = [APraw[0]/normAP, APraw[1]/normAP, APraw[2]/normAP]
    }
    // rendre AP orthogonal à V
    let dotAPV = AP[0]*V[0] + AP[1]*V[1] + AP[2]*V[2]
    var APo = [AP[0] - dotAPV*V[0], AP[1] - dotAPV*V[1], AP[2] - dotAPV*V[2]]
    let normAPo = sqrt(APo[0]*APo[0] + APo[1]*APo[1] + APo[2]*APo[2])
    if normAPo >= 1e-6 {
        APo = [APo[0]/normAPo, APo[1]/normAPo, APo[2]/normAPo]
    } else {
        APo = [1,0,0]
    }
    // ML = V x AP
    let ML = [
        V[1]*APo[2] - V[2]*APo[1],
        V[2]*APo[0] - V[0]*APo[2],
        V[0]*APo[1] - V[1]*APo[0]
    ]
    let normML = sqrt(ML[0]*ML[0] + ML[1]*ML[1] + ML[2]*ML[2])
    let MLn: [Double]
    if normML < 1e-6 {
        MLn = [0,1,0]
    } else {
        MLn = [ML[0]/normML, ML[1]/normML, ML[2]/normML]
    }
    // R = [V; AP; ML]
    return [V, APo, MLn]
}

fileprivate func applyRotation(ax: [Double], ay: [Double], az: [Double], R: [[Double]]) -> (aV: [Double], aAP: [Double], aML: [Double]) {
    let n = min(ax.count, min(ay.count, az.count))
    var aV = [Double](repeating: 0, count: n)
    var aAP = [Double](repeating: 0, count: n)
    var aML = [Double](repeating: 0, count: n)
    for i in 0..<n {
        let v = [ax[i], ay[i], az[i]]
        aV[i]  = R[0][0]*v[0] + R[0][1]*v[1] + R[0][2]*v[2]
        aAP[i] = R[1][0]*v[0] + R[1][1]*v[1] + R[1][2]*v[2]
        aML[i] = R[2][0]*v[0] + R[2][1]*v[1] + R[2][2]*v[2]
    }
    return (aV, aAP, aML)
}

// MARK: - IMUSegmentWindow

struct IMUSegmentWindow {
    let samples: [SensorSample]
    let fs: Double
}

// MARK: - FeatureExtractor principal

final class FeatureExtractor {

    /// Extrait la **dernière fenêtre de 20s** avec resampling à fs uniforme.
    func make20sSegment(from samples: [SensorSample]) -> IMUSegmentWindow? {
        guard samples.count >= 100 else { return nil }
        guard let t0 = samples.first?.t, let t1 = samples.last?.t else { return nil }
        let duration = t1 - t0
        guard duration >= 20.0 else { return nil }

        // approx fs natif
        var dts: [Double] = []
        for i in 1..<samples.count {
            let dt = samples[i].t - samples[i - 1].t
            if dt > 0 && dt.isFinite { dts.append(dt) }
        }
        let fs: Double
        if let medDt = dts.sorted().dropFirst(dts.count/4).first { // petit hack "median-ish"
            fs = 1.0 / medDt
        } else {
            fs = 100.0
        }

        // cible: dernière fenêtre de 20s
        let endTime = t1
        let startTime = endTime - 20.0
        // resample linéaire sur [start, end] avec pas 1/fs
        let nOut = Int(round(20.0 * fs))
        if nOut <= 0 { return nil }
        let dt = 1.0 / fs
        var tUniform = [Double](repeating: 0, count: nOut)
        for i in 0..<nOut {
            tUniform[i] = startTime + Double(i)*dt
        }

        func interp(_ values: [Double], _ times: [Double]) -> [Double] {
            var out = [Double](repeating: 0, count: tUniform.count)
            var j = 0
            for (i, t) in tUniform.enumerated() {
                while j + 1 < times.count && times[j + 1] < t {
                    j += 1
                }
                if j + 1 >= times.count {
                    out[i] = values.last ?? 0
                } else {
                    let t1 = times[j]
                    let t2 = times[j + 1]
                    let v1 = values[j]
                    let v2 = values[j + 1]
                    let alpha = (t - t1) / (t2 - t1 + 1e-12)
                    out[i] = v1 + alpha*(v2 - v1)
                }
            }
            return out
        }

        let times = samples.map { $0.t }
        let ax = interp(samples.map {$0.ax}, times)
        let ay = interp(samples.map {$0.ay}, times)
        let az = interp(samples.map {$0.az}, times)
        let gx = interp(samples.map {$0.gx}, times)
        let gy = interp(samples.map {$0.gy}, times)
        let gz = interp(samples.map {$0.gz}, times)

        var resampled: [SensorSample] = []
        resampled.reserveCapacity(nOut)
        for i in 0..<nOut {
            resampled.append(SensorSample(
                t: tUniform[i],
                ax: ax[i], ay: ay[i], az: az[i],
                gx: gx[i], gy: gy[i], gz: gz[i],
                qw: 0, qx: 0, qy: 0, qz: 0,
                gravx: 0, gravy: 0, gravz: 0,
                actType: nil
            ))
        }
        return IMUSegmentWindow(samples: resampled, fs: fs)
    }

    /// Extrait TOUTES les features demandées à partir de meta + segment.
    /// -> [String: Double] prêt pour le modèle CoreML.
    func extractFeatures(from segment: IMUSegmentWindow,
                         meta: SessionMeta) -> [String: Double] {

        let samples = segment.samples
        let fs = segment.fs

        // 1) Extraire signaux
        let ax = samples.map { $0.ax }
        let ay = samples.map { $0.ay }
        let az = samples.map { $0.az }
        let gx = samples.map { $0.gx }
        let gy = samples.map { $0.gy }
        let gz = samples.map { $0.gz }

        // 2) Orientation
        let R = buildRotation(ax: ax, ay: ay, az: az)
        let (aV, aAP, aML) = applyRotation(ax: ax, ay: ay, az: az, R: R)
        let aRes = zip(zip(aV, aAP), aML).map { v -> Double in
            let (u, ml) = v
            let (vv, ap) = u
            return sqrt(vv*vv + ap*ap + ml*ml)
        }

        // Gyro orienté
        let (gV, gAP, gML) = applyRotation(ax: gx, ay: gy, az: gz, R: R)
        let gRes = zip(zip(gV, gAP), gML).map { v -> Double in
            let (u, ml) = v
            let (vv, ap) = u
            return sqrt(vv*vv + ap*ap + ml*ml)
        }

        // 3) Détection de pas sur aV
        let stepParams = StepDetectParams()
        let (peaks, aV_bp, isi) = detectSteps(aV: aV, fs: fs, params: stepParams)

        let nSteps = peaks.count
        let stepFreqHz: Double = {
            guard isi.count > 0 else { return .nan }
            let m = nanmean(isi)
            return (m > 0) ? 1.0 / m : .nan
        }()

        // 4) aV_bp_use / masks : on prend tout le segment (cf simplification)
        let aV_use = aV
        let aAP_use = aAP
        let aML_use = aML
        let aV_bp_use = aV_bp.isEmpty ? aV : aV_bp

        let shortSeries = aV_bp_use.count < 1000

        // 5) PSD (Welch) sur aV_bp_use
        var domFreqHz = Double.nan
        var P1_over_Ptot = Double.nan
        var specEntropy = Double.nan
        var bpAVLow = Double.nan
        var bpAVMid = Double.nan
        var bpAVHigh = Double.nan
        var freqsAV: [Double] = []
        var psdAV: [Double] = []

        if !aV_bp_use.isEmpty {
            let nper = min(aV_bp_use.count, 512)
            let (freqs, psd) = welchPSD(signal: aV_bp_use, fs: fs, nperseg: nper)
            freqsAV = freqs
            psdAV = psd
            // bande 0.5–10
            var bandF: [Double] = []
            var bandP: [Double] = []
            for (f, p) in zip(freqs, psd) {
                if f >= 0.5 && f <= 10.0 {
                    bandF.append(f)
                    bandP.append(p)
                }
            }
            if !bandP.isEmpty {
                // freq dominante
                if let maxIdx = bandP.indices.max(by: { bandP[$0] < bandP[$1] }) {
                    domFreqHz = bandF[maxIdx]
                }
                // puissance totale + pic local
                var pTot = 0.0
                for i in 1..<bandF.count {
                    let dx = bandF[i] - bandF[i - 1]
                    pTot += 0.5*(bandP[i] + bandP[i - 1])*dx
                }
                if let idx = bandP.indices.max(by: { bandP[$0] < bandP[$1] }) {
                    let lo = max(0, idx - 1)
                    let hi = min(bandP.count, idx + 2)
                    var p1 = 0.0
                    if hi > lo + 1 {
                        for i in (lo+1)..<hi {
                            let dx = bandF[i] - bandF[i - 1]
                            p1 += 0.5*(bandP[i] + bandP[i - 1])*dx
                        }
                    }
                    P1_over_Ptot = p1 / (pTot + 1e-12)
                }
                specEntropy = spectralEntropy(bandP)
                // bandpower ratios
                let bandsAV = [
                    ("aV_bp_ratio_low_0_3Hz", 0.5, 3.0),
                    ("aV_bp_ratio_mid_3_8Hz", 3.0, 8.0),
                    ("aV_bp_ratio_high_8_15Hz", 8.0, 15.0)
                ]
                let ratios = bandpowerRatios(freqs: freqs, psd: psd, bands: bandsAV.map { ($0.0, $0.1, $0.2) })
                bpAVLow = ratios["bp_ratio_aV_bp_ratio_low_0_3Hz"] ?? .nan
                bpAVMid = ratios["bp_ratio_aV_bp_ratio_mid_3_8Hz"] ?? .nan
                bpAVHigh = ratios["bp_ratio_aV_bp_ratio_high_8_15Hz"] ?? .nan
            }
        }

        // 6) AP/ML bandpower 0.5–10 pour ML_over_AP_power
        func bandPower0_5_10(_ sig: [Double]) -> Double {
            let (f, p) = welchPSD(signal: sig, fs: fs, nperseg: min(sig.count, 512))
            var sum = 0.0
            for i in 1..<f.count {
                let f1 = f[i - 1], f2 = f[i]
                if f2 < 0.5 || f1 > 10.0 { continue }
                let dx = f2 - f1
                sum += 0.5*(p[i] + p[i - 1])*dx
            }
            return sum
        }
        let pAP = bandPower0_5_10(aAP_use)
        let pML = bandPower0_5_10(aML_use)
        let ML_over_AP = pAP.isFinite && pAP > 0 ? pML / (pAP + 1e-12) : .nan

        // 7) Smoothness / entropy / HR / DFA / stride-var sur aV
        let SPARC_aV = computeSPARC(signal: aV_bp_use, fs: fs)
        let SampEn_aV = sampleEntropy(aV_bp_use, m: 2, r: 0.2)
        let HR_V: Double = {
            guard !freqsAV.isEmpty, domFreqHz.isFinite, domFreqHz > 0 else { return .nan }
            return harmonicRatio(from: freqsAV, psd: psdAV, f0: domFreqHz)
        }()
        let DFA_aV: Double = {
            guard !shortSeries else { return .nan }
            return dfaAlpha(aV_bp_use)
        }()
        let strideVarAutocorr_aV: Double = {
            guard !shortSeries, stepFreqHz.isFinite, stepFreqHz > 0 else { return .nan }
            return strideToStrideAutocorr(aV_bp_use, fs: fs, stepFreqHz: stepFreqHz)
        }()

        // 8) Gait symmetry sur les step times
        let (gaitSymMean, gaitSymStd) = gaitSymmetryFeatures(stepTimes: isi)

        // 9) Corr & sway area
        func swayCorr(_ x: [Double], _ y: [Double]) -> Double {
            return corr(x, y)
        }
        let corr_aV_aAP = swayCorr(aV, aAP)
        let corr_aV_aML = swayCorr(aV, aML)
        let corr_aAP_aML = swayCorr(aAP, aML)

        let swayArea: Double = {
            let x = aAP
            let y = aML
            let sx = nanstd(x)
            let sy = nanstd(y)
            if sx <= 0 || sy <= 0 { return .nan }
            let rho = corr(x, y)
            let r = rho.isFinite ? rho : 0.0
            return 5.991 * Double.pi * sx * sy * sqrt(max(0.0, 1.0 - r*r))
        }()

        // 10) Step / stride timing + autocorr
        let stepTimeCVVal = stepTimeCV(peaks: peaks, fs: fs)
        let (stepTimeMean, stepTimeStd, stepRegularity) = stepTimeStats(peaks: peaks, fs: fs)
        let (strideTimeMean, strideTimeStd, strideTimeCV, stepAsymmetry) = strideTimeFeatures(peaks: peaks, fs: fs)
        let (acStep, acStride, gaitStabIdx) = autocorrGaitFeatures(sig: aV_bp_use, fs: fs, isi: isi)

        // 11) Stats de base pour (aV, aAP, aML, aRes)
        func fillStats(prefix: String, signal: [Double], feats: inout [String: Double]) {
            let arr = signal
            feats["\(prefix)_mean"] = nanmean(arr)
            feats["\(prefix)_std"] = nanstd(arr)
            feats["\(prefix)_max"] = arr.max() ?? .nan
            feats["\(prefix)_min"] = arr.min() ?? .nan
            feats["\(prefix)_range"] = (feats["\(prefix)_max"] ?? .nan) - (feats["\(prefix)_min"] ?? .nan)
            // skew
            let m = nanmean(arr)
            let sd = nanstd(arr)
            if sd.isFinite && sd > 0 {
                var m3 = 0.0, m4 = 0.0
                let n = Double(arr.count)
                for v in arr {
                    let d = v - m
                    m3 += d*d*d
                    m4 += d*d*d*d
                }
                m3 /= n; m4 /= n
                feats["\(prefix)_skew"] = m3 / pow(sd, 3.0)
                feats["\(prefix)_kurt"] = m4 / pow(sd, 4.0)
            } else {
                feats["\(prefix)_skew"] = .nan
                feats["\(prefix)_kurt"] = .nan
            }
            feats["\(prefix)_rms"] = sqrt(arr.reduce(0) { $0 + $1*$1 } / Double(max(1, arr.count)))
            feats["\(prefix)_mad"] = robustMAD(arr)
            feats["\(prefix)_zc_rate"] = zeroCrossRate(arr, fs: fs)
        }

        var feats: [String: Double] = [:]
        for name in FeatureList.all { feats[name] = .nan }

        fillStats(prefix: "aV", signal: aV, feats: &feats)
        fillStats(prefix: "aAP", signal: aAP, feats: &feats)
        fillStats(prefix: "aML", signal: aML, feats: &feats)
        fillStats(prefix: "aRes", signal: aRes, feats: &feats)

        // vertical gait features déjà calculées
        feats["dom_freq_hz"] = domFreqHz
        feats["P1_over_Ptot"] = P1_over_Ptot
        feats["spec_entropy"] = specEntropy
        feats["bp_ratio_aV_bp_ratio_low_0_3Hz"] = bpAVLow
        feats["bp_ratio_aV_bp_ratio_mid_3_8Hz"] = bpAVMid
        feats["bp_ratio_aV_bp_ratio_high_8_15Hz"] = bpAVHigh
        feats["ML_over_AP_power"] = ML_over_AP
        feats["SPARC_aV"] = SPARC_aV
        feats["SampEn_aV"] = SampEn_aV
        feats["HR_V"] = HR_V
        feats["DFA_aV"] = DFA_aV
        feats["stride_var_autocorr_aV"] = strideVarAutocorr_aV
        feats["gait_sym_mean"] = gaitSymMean
        feats["gait_sym_std"] = gaitSymStd
        feats["corr_aV_aAP"] = corr_aV_aAP
        feats["corr_aV_aML"] = corr_aV_aML
        feats["corr_aAP_aML"] = corr_aAP_aML
        feats["sway_area"] = swayArea
        feats["step_time_cv"] = stepTimeCVVal
        feats["step_time_mean"] = stepTimeMean
        feats["step_time_std"] = stepTimeStd
        feats["step_regularity"] = stepRegularity
        feats["stride_time_mean"] = strideTimeMean
        feats["stride_time_std"] = strideTimeStd
        feats["stride_time_cv"] = strideTimeCV
        feats["step_asymmetry_index"] = stepAsymmetry
        feats["acorr_aV_step"] = acStep
        feats["acorr_aV_stride"] = acStride
        feats["gait_stability_index"] = gaitStabIdx

        // 12) Gyro stats (gV, gAP, gML, gRes)
        fillStats(prefix: "gV", signal: gV, feats: &feats)
        fillStats(prefix: "gAP", signal: gAP, feats: &feats)
        fillStats(prefix: "gML", signal: gML, feats: &feats)
        fillStats(prefix: "gRes", signal: gRes, feats: &feats)

        // SPARC/SampEn/DFA sur gV
        let SPARC_gV = computeSPARC(signal: gV, fs: fs)
        let SampEn_gV = sampleEntropy(gV, m: 2, r: 0.2)
        let gV_bp = gV // simplification : tu peux bandpasser gV comme dans Python
        let DFA_gV = shortSeries ? .nan : dfaAlpha(gV_bp)
        let strideVarAutocorr_gV = (!shortSeries && stepFreqHz.isFinite && stepFreqHz > 0)
            ? strideToStrideAutocorr(gV_bp, fs: fs, stepFreqHz: stepFreqHz)
            : .nan

        feats["SPARC_gV"] = SPARC_gV
        feats["SampEn_gV"] = SampEn_gV
        feats["DFA_gV"] = DFA_gV
        feats["stride_var_autocorr_gV"] = strideVarAutocorr_gV

        // band ratios sur gV
        let (freqs_g, psd_g) = welchPSD(signal: gV_bp, fs: fs, nperseg: min(gV_bp.count, 512))
        if !freqs_g.isEmpty {
            let bandsG = [
                ("gV_bp_ratio_low_0_3Hz", 0.5, 3.0),
                ("gV_bp_ratio_mid_3_8Hz", 3.0, 8.0),
                ("gV_bp_ratio_high_8_15Hz", 8.0, 15.0),
            ]
            let ratiosG = bandpowerRatios(freqs: freqs_g, psd: psd_g, bands: bandsG.map { ($0.0, $0.1, $0.2) })
            feats["bp_ratio_gV_bp_ratio_low_0_3Hz"] = ratiosG["bp_ratio_gV_bp_ratio_low_0_3Hz"] ?? .nan
            feats["bp_ratio_gV_bp_ratio_mid_3_8Hz"] = ratiosG["bp_ratio_gV_bp_ratio_mid_3_8Hz"] ?? .nan
            feats["bp_ratio_gV_bp_ratio_high_8_15Hz"] = ratiosG["bp_ratio_gV_bp_ratio_high_8_15Hz"] ?? .nan
        }

        // 13) Meta numériques : age_years, height_in, weight_lb, n_steps
        func parseDouble(_ s: String?) -> Double {
            guard let s = s, !s.isEmpty else { return .nan }
            return Double(s) ?? .nan
        }
        feats["age_years"] = parseDouble(meta.age_years)
        // tu ajouteras height_in, weight_lb quand tu les auras dans SessionMeta
        // pour l'instant, on met NaN si absents dans la struct
        feats["height_in"] = .nan
        feats["weight_lb"] = .nan
        feats["n_steps"] = Double(nSteps)

        return feats
    }
}
