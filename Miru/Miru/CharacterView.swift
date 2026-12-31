import SwiftUI

struct CharacterView: View {
    let member: CastMember
    @Environment(\.dismiss) private var dismiss
    @State private var profile: CharacterProfile?
    @State private var failed = false
    @State private var retry = 0
    @FocusState private var actorID:Int?

    private var facts:[String] {
        guard let profile else { return [] }
        return [profile.age.map { "Age " + $0 },profile.gender,
                profile.dateOfBirth?.display.map { "Born " + $0 },
                profile.bloodType.map { "Blood type " + $0 }].compactMap { $0 }
    }

    var body: some View {
        ZStack(alignment:.topTrailing) {
            ScrollView {
                VStack(alignment:.leading,spacing:Layout.tv ? 26 : 18) {
                    // Header + portrait is focusable so pressing Up from Voice Actors scrolls all the way to the top.
                    HStack(alignment:.top,spacing:Layout.tv ? 34 : 20) {
                        Artwork(url:profile?.image?.large ?? member.image?.medium)
                            .frame(width:Layout.tv ? 210 : 144,height:Layout.tv ? 296 : 204)
                            .clipShape(RoundedRectangle(cornerRadius:16))
                        VStack(alignment:.leading,spacing:Layout.tv ? 12 : 8) {
                            if let role = member.role {
                                Text(role.capitalized + " character").font(.headline).foregroundStyle(.orange)
                            }
                            Text(member.name.full ?? "Unknown").font(Layout.sheetTitle).lineLimit(2)
                            if let native = member.name.native, native != member.name.full {
                                Text(native).font(.title3).foregroundStyle(.secondary)
                            }
                            if !facts.isEmpty { Text(facts.joined(separator:"  ·  ")).foregroundStyle(.secondary) }
                            #if os(macOS)
                            Link("Full profile ↗",destination:URL(string:"https://anilist.co/character/\(member.id)")!)
                            #endif
                        }
                        .padding(.trailing,Layout.tv ? 160 : 96)
                        .frame(maxWidth:.infinity,alignment:.leading)
                    }
                    #if os(tvOS)
                    .focusable().focusEffectDisabled()
                    #endif
                    Text("Voice actors").font(Layout.sheetHeading)
                    if member.actors.isEmpty {
                        Text("No voice credits listed for this appearance.").foregroundStyle(.secondary)
                    } else {
                        ScrollView(.horizontal,showsIndicators:false) {
                            LazyHStack(alignment:.top,spacing:Layout.gutter) {
                                ForEach(member.actors) { actor in
                                    VStack(spacing:8) {
                                        AsyncImage(url:actor.image?.medium) { image in
                                            image.resizable().scaledToFill()
                                        } placeholder: {
                                            Color.indigo.opacity(0.25).overlay(Image(systemName:"person.fill"))
                                        }
                                        .frame(width:Layout.tv ? 132 : 86,height:Layout.tv ? 132 : 86)
                                        .clipShape(Circle())
                                        .overlay(Circle().strokeBorder(actorID == actor.id ? .white : .clear,lineWidth:4))
                                        Text(actor.name.full ?? actor.name.native ?? "Unknown").font(.headline).lineLimit(2)
                                        Text(actor.languageV2 ?? "Unspecified").foregroundStyle(.secondary).font(.caption)
                                    }
                                    .multilineTextAlignment(.center)
                                    .frame(width:Layout.tv ? 210 : 128)
                                    .focusable().focusEffectDisabled().focused($actorID,equals:actor.id)
                                }
                            }.padding(.vertical,8)
                        }.miruFocusSection()
                    }
                    Text("Biography").font(Layout.sheetHeading)
                    if let profile {
                        let paragraphs = profile.biography.components(separatedBy:"\n").filter { !$0.isEmpty }
                        if paragraphs.isEmpty { Text("No biography available.").foregroundStyle(.secondary) }
                        ForEach(paragraphs.indices,id:\.self) { index in
                            Text(verbatim:paragraphs[index]).lineSpacing(4).frame(maxWidth:.infinity,alignment:.leading)
                                .fixedSize(horizontal:false,vertical:true)
                                #if os(tvOS)
                                .focusable().focusEffectDisabled()
                                #else
                                .textSelection(.enabled)
                                #endif
                        }
                    } else if failed {
                        Button("Retry biography") { retry += 1 }
                    } else { ProgressView() }
                }
                .padding(Layout.tv ? 36 : 24)
            }

            DoneButton { dismiss() }
                .padding(Layout.tv ? 28 : 18)
        }
        .frame(width:Layout.sheetWidth,height:Layout.sheetHeight,alignment:.topLeading)
        .controlSize(Layout.controls)
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
        .task(id:retry) {
            failed = false
            do { profile = try await AniList.profile(member.id) }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}
