import Charts
import Foundation
import SwiftUI

struct CarbView: ChartContent {
    let glucoseData: [GlucoseStored]
    let units: GlucoseUnits
    let carbData: [CarbEntryStored]
    let fpuData: [CarbEntryStored]
    let minValue: Decimal

    var body: some ChartContent {
        drawCarbs()
        drawFpus()
    }

    private func drawCarbs() -> some ChartContent {
        ForEach(carbData) { carb in
            let carbAmount = carb.carbs
            let carbDate = carb.date ?? Date()

            if let glucose = MainChartHelper.timeToNearestGlucose(
                glucoseValues: glucoseData,
                time: carbDate.timeIntervalSince1970
            )?.glucose {
                let yPosition = (units == .mgdL ? Decimal(glucose) : Decimal(glucose).asMmolL) - MainChartHelper
                    .bolusOffset(units: units)
                let size = min(
                    MainChartHelper.Config.carbsSize + CGFloat(carbAmount) * MainChartHelper.Config.carbsScale,
                    MainChartHelper.Config.maxCarbSize
                )

                PointMark(
                    x: .value("Time", carbDate, unit: .second),
                    y: .value("Value", yPosition)
                )
                // Rescue carbs (not counted or dosed) are drawn in teal and
                // prefixed "R" so they can be told apart from meal carbs.
                .symbol {
                    Image(systemName: "arrowtriangle.down.fill").font(.system(size: size))
                        .foregroundStyle(carb.isRescueCarbs ? Color.teal : Color.orange)
                        .rotationEffect(.degrees(180))
                }
                .annotation(position: .bottom) {
                    Text(
                        (carb.isRescueCarbs ? "R" : "") +
                            (Formatter.integerFormatter.string(from: carbAmount as NSNumber) ?? "")
                    )
                    .font(.caption2)
                    .foregroundStyle(carb.isRescueCarbs ? Color.teal : Color.primary)
                }
            }
        }
    }

    private func drawFpus() -> some ChartContent {
        ForEach(fpuData, id: \.id) { fpu in
            let fpuAmount = fpu.carbs
            let size = (MainChartHelper.Config.fpuSize + CGFloat(fpuAmount) * MainChartHelper.Config.carbsScale) * 1.8
            let yPosition = minValue // value is parsed to mmol/L when passed into struct based on user settings

            PointMark(
                x: .value("Time", fpu.date ?? Date(), unit: .second),
                y: .value("Value", yPosition)
            )
            .symbolSize(size)
            .foregroundStyle(Color.brown)
        }
    }
}

/// Labels logged from the Trio Log watch app ("ate small, fast", "didn't eat").
/// Display only: a label carries no carbs and is never dosed for.
struct WatchLabelView: ChartContent {
    let glucoseData: [GlucoseStored]
    let units: GlucoseUnits
    let labels: [WatchLabel]

    var body: some ChartContent {
        ForEach(labels) { label in
            if let glucose = MainChartHelper.timeToNearestGlucose(
                glucoseValues: glucoseData,
                time: label.date.timeIntervalSince1970
            )?.glucose {
                // Below the reading, under where a carb marker would sit.
                let yPosition = (units == .mgdL ? Decimal(glucose) : Decimal(glucose).asMmolL) -
                    MainChartHelper.bolusOffset(units: units) * 2

                PointMark(
                    x: .value("Time", label.date, unit: .second),
                    y: .value("Value", yPosition)
                )
                .symbol {
                    Image(systemName: "applewatch").font(.system(size: 11)).foregroundStyle(Color.purple)
                }
                .annotation(position: .bottom) {
                    Text(label.text).font(.caption2).foregroundStyle(Color.purple)
                }
            }
        }
    }
}
