import SwiftUI
import MapKit

struct BottomSheet: View {
    @Binding var sheetDetent: PresentationDetent
    @FocusState var isFocused: Bool
    
    @State private var searchText = ""
    
    var body: some View {
        ScrollView {
            
        }
        .safeAreaInset(edge: .top) {
            HStack(spacing: 10) {
                TextField("Search...", text: $searchText)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .glassEffect(.regular, in: .capsule)
                    .focused($isFocused)
                
                Button {
                    if isFocused {
                        isFocused = false
                    } else {
                        // Profile action
                    }
                } label: {
                    ZStack {
                        if isFocused {
                            Image(systemName: "xmark")
                                .font(.title2)
                                .fontWeight(.semibold)
                                .foregroundStyle(.primary)
                                .frame(width: 48, height: 48)
                                .glassEffect(in: .circle)
                                .transition(.blurReplace)
                        } else {
                            Text("XX")
                                .font(.title2.bold())
                                .foregroundStyle(.black)
                                .frame(width: 48, height: 48)
                                .glassEffect(in: .circle)
                                .transition(.blurReplace)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 80)
            .padding(.top, 5)
        }
        .animation(
            .interpolatingSpring(duration: 0.3, bounce: 0, initialVelocity: 0),
            value: isFocused
        )
        .onChange(of: isFocused) { oldValue, newValue in
            sheetDetent = newValue ? .large : .height(350)
        }
    }
}

#Preview {
    @Previewable @State var showBottomSheet = true
    @Previewable @State var sheetDetent: PresentationDetent = .height(80)
    @Previewable @State var sheetHeight: CGFloat = 0
    @Previewable @State var animationDuration: CGFloat = 0
    @Previewable @State var toolbarOpacity: CGFloat = 1
    @Previewable @State var safeAreaBottomInset: CGFloat = 0
    
    @ViewBuilder
    func BottomFloatingToolBar() -> some View {
        VStack(spacing: 35) {
            Button("", systemImage: "car.fill", action: {})
            
            Button("", systemImage: "location", action: {})
        }
        .font(.title3)
        .foregroundStyle(.primary)
        .padding(.vertical, 20)
        .padding(.horizontal, 10)
        .glassEffect(.regular, in: .capsule)
    }
    
    return Map()
        .safeAreaInset(edge: .bottom) {
            // Move Apple Maps Legal copyright symbol up
            Rectangle()
                .foregroundStyle(.clear)
                .frame(height: 50)
        }
        .sheet(isPresented: $showBottomSheet) {
            BottomSheet(sheetDetent: $sheetDetent)
                .presentationDetents([.height(80), .height(350), .large], selection: $sheetDetent)
                .presentationBackgroundInteraction(.enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    max(min(geometry.size.height, 400 + safeAreaBottomInset), 0)
                } action: { oldValue, newValue in
                    sheetHeight = min(newValue, 350 + safeAreaBottomInset)
                    
                    // Opacity
                    let progress = max(min((newValue - (350 + safeAreaBottomInset)) / 50, 1), 0)
                    toolbarOpacity = 1 - progress
                    
                    // Animation Duration
                    let diff = abs(newValue - oldValue)
                    let duration = max(min(diff / 100, 0.3), 0)
                    animationDuration = duration
                }
                .ignoresSafeArea()
                .interactiveDismissDisabled()

        }
        .overlay(alignment: .bottomTrailing) {
            BottomFloatingToolBar()
                .opacity(toolbarOpacity)
                .offset(y: -sheetHeight)
                .animation(
                    .interpolatingSpring(
                        duration: animationDuration,
                        bounce: 0,
                        initialVelocity: 0
                    ),
                    value: sheetHeight
                )
                .padding(.trailing, 15)
                .offset(y: safeAreaBottomInset - 10)
        }
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.safeAreaInsets.bottom
        } action: { newValue in
            safeAreaBottomInset = newValue
        }
}
