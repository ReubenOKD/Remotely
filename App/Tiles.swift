import SwiftUI

struct SettingsView: View {
    let choose: (TVBrand?) -> Void
    var preferences: () -> Void
    @ViewState private var hisense = false

    struct Option: Identifiable {
        var name: String
        var brand: TVBrand?
        var colour: Color
        var id: String { name }
        init(_ name: String, _ brand: TVBrand?, _ colour: Color) { self.name = name; self.brand = brand; self.colour = colour }
    }
    private let brands: [Option] = [
        .init("Roku",.roku,Palette.violet),.init("LG",.lg,Color(red:0.67,green:0,blue:0.23)),
        .init("Samsung",.samsung,Color(red:0.02,green:0.40,blue:0.87)),.init("Android TV",.androidTV,Color(red:0.32,green:0.60,blue:0.20)),
        .init("Fire TV",.fireTV,Color(red:0.91,green:0.30,blue:0.02)),.init("Hisense",nil,Color(red:0.0,green:0.60,blue:0.61)),
        .init("Sony",.sony,.white),.init("Vizio",.vizio,.white),.init("Philips",.philips,Color(red:0.03,green:0.26,blue:0.60)),
        .init("Panasonic",.panasonic,Color(red:0.0,green:0.20,blue:0.55)),.init("Kodi",.kodi,Color(red:0.07,green:0.55,blue:0.78))
    ]
    var body: some View {
        ScrollView { controls }
        .confirmationDialog("Which system runs on your Hisense?",isPresented:$hisense,titleVisibility:.visible) {
            ForEach([TVBrand.androidTV,.roku,.fireTV,.vidaa,.renderer,.assistant]) { brand in
                Button(brand.title) { choose(brand) }
            }
            Button("Find automatically") { choose(nil) }
        } message: { Text("Check Settings › About on the TV. VIDAA sets with PIN pairing need a compatible bridge for full navigation.") }
    }
    var controls: some View {
        VStack(spacing:11) {
                ForEach(brands) { item in
                    Button {
                        if item.brand == nil { hisense = true } else { choose(item.brand) }
                    } label: {
                        Text(item.name).font(.system(size:27,weight:.bold,design:.rounded))
                            .foregroundStyle(item.colour == .white ? Color.black : .white)
                            .frame(maxWidth:.infinity,minHeight:56)
                            .background(item.colour.gradient,in:RoundedRectangle(cornerRadius:18,style:.continuous))
                            .overlay(RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(.white.opacity(0.14)))
                    }.buttonStyle(.plain)
                }
                Button("All TVs and other connections") { choose(nil) }.frame(minHeight:44)
                Button("Preferences",action:preferences).frame(minHeight:44)
            }
            .padding(.horizontal,28).padding(.vertical,20).frame(maxWidth:500).frame(maxWidth:.infinity)
    }
}

struct AppTile: View {
    let app: TVApp
    var favourite: Bool
    var launch: () -> Void
    var toggle: () -> Void
    private var style: (Color,Color,String) {
        let n = app.name.lowercased()
        if n.contains("netflix") { return (.white,Color(red:0.86,green:0,blue:0.08),"NETFLIX") }
        if n.contains("youtube") && !n.contains("music") { return (.white,.black,"YouTube") }
        if n.contains("spotify") { return (.black,Color(red:0.12,green:0.84,blue:0.4),"Spotify") }
        if n.contains("apple tv") { return (.black,.white,"TV") }
        if n.contains("music") { return (.pink,.white,app.name) }
        if n.contains("disney") { return (Color(red:0.01,green:0.17,blue:0.42),.white,"Disney+") }
        if n.contains("prime video") { return (Color(red:0,green:0.35,blue:0.64),.white,"prime video") }
        if n.contains("plex") { return (.black,.orange,"PLEX") }
        let colours: [Color] = [Palette.violet,.indigo,.teal,Color(red:0.7,green:0.1,blue:0.24),Color(white:0.24)]
        return (colours[app.name.utf8.reduce(0){ $0 + Int($1) } % colours.count],.white,app.name)
    }
    var body: some View {
        let styling = style
        VStack(spacing:6) {
            Button(action:launch) {
                ZStack {
                    RoundedRectangle(cornerRadius:16,style:.continuous).fill(styling.0.gradient)
                    HStack(spacing:4) {
                        if styling.2 == "YouTube" { Image(systemName:"play.rectangle.fill").foregroundStyle(.red) }
                        if styling.2 == "TV" { Image(systemName:"apple.logo") }
                        if styling.2 == "Spotify" { Image(systemName:"waveform.circle.fill") }
                        Text(styling.2).fontWeight(.heavy).lineLimit(2).minimumScaleFactor(0.5).multilineTextAlignment(.center)
                    }.font(.system(size:24,weight:.bold,design:.rounded)).foregroundStyle(styling.1).padding(.horizontal,10)
                }.aspectRatio(1.45,contentMode:.fit).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Open \(app.name)")
            Button(action:toggle) {
                HStack(spacing:5) {
                    Image(systemName:favourite ? "star.fill" : "star").foregroundStyle(favourite ? .yellow : .secondary)
                    Text(app.name).lineLimit(1)
                }.font(.caption.weight(.medium)).frame(maxWidth:.infinity,minHeight:24).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel((favourite ? "Unpin " : "Pin ") + app.name)
        }
    }
}

