import SwiftUI
@main struct VozconmigoApp: App {
    var body: some Scene { WindowGroup { FreeView() } }
}
struct FreeView: View {
    @State private var active = true
    let voice = Color(red:0.02,green:0.61,blue:0.56)
    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                HStack {
                    Text("자유 연습").font(.largeTitle.bold())
                    Spacer()
                    Text("스피커").font(.caption.bold()).padding(8).background(Color.white).cornerRadius(16)
                }
                VStack(spacing:13) {
                    HStack {
                        Text(active ? "●  발성 중" : "대기 중").foregroundColor(voice)
                        Spacer()
                        Text(active ? "441.0 Hz" : "— Hz")
                    }.font(.subheadline)
                    Text(active ? "2옥타브 라" : "—").font(.system(size:48,weight:.bold))
                    HStack {
                        Text("−50")
                        Spacer()
                        Text(active ? "+4 cent" : "0").foregroundColor(voice)
                        Spacer()
                        Text("+50")
                    }.font(.caption)
                    GeometryReader { g in
                        ZStack {
                            Color.gray.opacity(0.12)
                            Path { p in
                                for j in 0...5 {
                                    let y = CGFloat(j)*26 + 24
                                    p.move(to: CGPoint(x:0,y:y))
                                    p.addLine(to: CGPoint(x:g.size.width,y:y))
                                }
                            }.stroke(Color.gray.opacity(0.3),lineWidth:1)
                            if active {
                                Path { p in
                                    let heights = [134,128,130,129,108,101,105,102,79,74,79,77,55,48,53,49,51,47,51,49,50]
                                    for i in 0...20 {
                                        let pt = CGPoint(x:g.size.width * CGFloat(i+1)/24,y:CGFloat(heights[i]))
                                        if i == 0 { p.move(to:pt) } else { p.addLine(to:pt) }
                                    }
                                }.stroke(voice,lineWidth:3)
                            }
                        }
                    }.frame(height:172)
                    GeometryReader { g in
                        HStack(spacing:1) {
                            ForEach(0..<14) { i in
                                Rectangle().fill(active && i == 5 ? voice : Color.white)
                            }
                        }.background(Color.gray).border(Color.gray)
                        ForEach(0..<13) { i in
                            if i != 2 && i != 6 && i != 9 {
                                RoundedRectangle(cornerRadius:2).fill(Color.black).frame(width:12,height:34).offset(x:g.size.width * CGFloat(i+1)/14 - 6)
                            }
                        }
                    }.frame(height:54)
                    HStack {
                        stat("최저음",active ? "2옥 도" : "—")
                        Spacer()
                        stat("최고음",active ? "2옥 라" : "—")
                        Spacer()
                        stat("입력",active ? "−21 dBFS" : "—")
                    }
                    GeometryReader { g in
                        Color.gray.opacity(0.2)
                        Rectangle().fill(voice).frame(width:active ? g.size.width*0.74 : 0)
                        Rectangle().fill(Color.black).frame(width:2).offset(x:g.size.width*0.38)
                    }.frame(height:6)
                }.padding(16).background(Color.white).cornerRadius(20)
                Button(action:{ active.toggle() }) {
                    Text(active ? "예시 멈추기" : "예시 재생").bold().foregroundColor(Color.white).padding(14).frame(maxWidth:.infinity).background(voice).cornerRadius(14)
                }
                Text("미리보기 · 실제 마이크 대신 예시 음정을 사용합니다.").font(.caption).foregroundColor(Color.gray)
            }.padding(16)
        }.background(Color(red:0.95,green:0.96,blue:0.97))
    }
    func stat(_ title:String,_ value:String) -> some View {
        VStack { Text(title).font(.caption).foregroundColor(Color.gray)
            Text(value).font(.subheadline.bold()) }
    }
}
