import Foundation
import Testing
@testable import EAIPDataCore

@Suite("Airport weather")
struct AirportWeatherTests {
    @Test func parsesReportsAndFormatsConditions() throws {
        let json = #"""
        {
          "metar": [{"rawOb":"METAR ZBAA 091430Z VRB01MPS CAVOK M07/M10 Q1029 NOSIG", "reportTime":"2026-12-09T14:30:00.000Z", "obsTime":1796826600, "temp":-7, "dewp":-10, "wdir":"VRB", "wspd":"2", "visib":"6+", "altim":1029, "cover":"CAVOK", "fltCat":"VFR", "clouds":[]}],
          "taf": [{"rawTAF":"TAF ZBAA", "issueTime":"2026-12-09T09:01:00.000Z", "validTimeFrom":1796817600, "validTimeTo":1796925600, "fcsts":[{"timeFrom":1796835600, "timeTo":1796868000, "timeBec":1796839200, "fcstChange":"BECMG", "probability":30, "wdir":360, "wspd":6, "visib":1.74, "wxString":"-SN", "clouds":[{"cover":"NSC","base":null}]}]}]
        }
        """#
        let weather = try JSONDecoder().decode(AirportWeatherReport.self, from: Data(json.utf8))
        let metar = try #require(weather.metar)
        #expect(metar.observed == Date(timeIntervalSince1970: 1796826600))
        #expect(metar.windVariable)
        #expect(metar.windSpeed == 2)
        #expect(AirportWeatherText.visibility(metar.visibility) == "能见 ≥6 SM")
        #expect(AirportWeatherText.visibility(metar.visibility, includesLabel: false) == "≥6 SM")
        #expect(AirportWeatherText.wind(direction: metar.windDirection, variable: metar.windVariable, speed: metar.windSpeed, gust: nil) == "不定 2 kt")
        #expect(AirportWeatherText.sky(metar.clouds, cover: metar.cover) == "CAVOK")
        #expect(AirportWeatherText.wind(direction: 310, variable: false, speed: nil, gust: nil) == "310° — kt")
        let forecast = try #require(weather.taf?.forecasts.first)
        #expect(forecast.becomes == Date(timeIntervalSince1970: 1796839200))
        #expect(forecast.to == Date(timeIntervalSince1970: 1796868000))
        #expect(AirportWeatherText.visibility(forecast.visibility) == "能见 1.7 SM")
        #expect(AirportWeatherText.weather(forecast.weather) == "小雪")
        #expect(AirportWeatherText.sky(forecast.clouds, cover: nil) == "无重要云")
    }

    @Test func parsesForecastTemperaturesInReportOrder() throws {
        let json = #"""
        {
          "taf": [{"fcsts": [
            {"temp": [{"surfaceTemp": 0, "maxOrMin": "MAX"}, {"surfaceTemp": "-9", "maxOrMin": "MIN"}]},
            {"fcstChange": "BECMG", "temp": []}
          ]}]
        }
        """#
        let report = try JSONDecoder().decode(AirportWeatherReport.self, from: Data(json.utf8))
        let forecasts = try #require(report.taf?.forecasts)
        let temperatures = try #require(forecasts.first?.temperatures)
        #expect(temperatures.map(\.kind) == [.maximum, .minimum])
        #expect(temperatures.map(\.celsius) == [0, -9])
        #expect(forecasts.last?.change == "BECMG")
        #expect(forecasts.last?.temperatures.isEmpty == true)
    }

    @Test func supportsEmptyAndPartialReports() throws {
        for json in [#"{"metar":null,"taf":{}}"#, #"{"metar":[{}],"taf":[]}"#] {
            let weather = try JSONDecoder().decode(AirportWeatherReport.self, from: Data(json.utf8))
            #expect(!weather.hasReport)
        }
        let weather = try JSONDecoder().decode(
            AirportWeatherReport.self,
            from: Data(#"{"metar":[{"rawOb":"METAR ZBAA"}],"taf":null}"#.utf8)
        )
        #expect(weather.metar?.raw == "METAR ZBAA")
        #expect(weather.taf == nil)
    }

    @Test func malformedOrErrorResponseIsNotEmptyWeather() throws {
        for json in [#"{}"#, #"{"error":"unavailable"}"#, #"{"metar":null,"taf":{"error":"upstream"}}"#] {
            #expect(throws: (any Error).self) {
                try JSONDecoder().decode(AirportWeatherReport.self, from: Data(json.utf8))
            }
        }
    }

    @Test func requestUsesNormalizedICAOAndChecksHTTPStatus() async throws {
        let client = AirportWeatherClient { url in
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            #expect(components?.host == "api.skylineflyleague.cn")
            #expect(components?.queryItems?.first?.value == "ZBAA")
            return .init(data: Data(#"{"metar":null,"taf":[]}"#.utf8), status: 200)
        }
        let weather = try await client.fetch(icao: " zbaa ")
        #expect(!weather.hasReport)
        let failing = AirportWeatherClient { _ in .init(data: Data(), status: 503) }
        await #expect(throws: AirportWeatherError.self) { try await failing.fetch(icao: "ZBAA") }
        await #expect(throws: AirportWeatherError.self) { try await client.fetch(icao: "ZB A") }
    }
}
