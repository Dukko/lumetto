// Small icons next to events and reminders, worked out from the title: the person's own choices
// first, then plain word rules. No icon unless a word clearly calls for it (the on-device model
// guessed too often). Shared with the iOS app, so no AppKit or UIKit here.
import Foundation

/// One icon, with the words that call for it and the other words the picker's search finds it by.
struct Glyph: Identifiable {
    let name: String, symbol: String, words: [String], also: [String], searchWords: [String]
    var id: String { symbol }

    init(_ name: String, _ symbol: String, _ words: String = "", _ also: String = "") {
        self.name = name
        self.symbol = symbol
        let w = words.split(separator: ",").map(String.init)
        let a = also.split(separator: ",").map(String.init)
        self.words = w
        self.also = a
        self.searchWords = ([name] + w + a).flatMap(Glyphs.words)
    }

    /// Every icon there is. Apple's symbols that may only stand for its own products are left out.
    static let groups: [GlyphGroup] = [
        GlyphGroup(title: "Health", glyphs: [
            Glyph("doctor", "stethoscope", "doctor,annual physical,physical exam,checkup,clinic,pediatrician,dermatologist,obgyn,urgent care", "health,appointment,medical"),
            Glyph("dentist", "mouth.fill", "dentist,dental,orthodontist,teeth cleaning", "tooth,teeth,braces"),
            Glyph("eye doctor", "eyeglasses", "optometrist,eye exam,eye doctor,optician,glasses", "vision,contacts,sight"),
            Glyph("medicine", "pills.fill", "medication,meds,prescription,pharmacy,vitamins,refill", "pill,drug"),
            Glyph("shot", "syringe.fill", "flu shot,vaccine,vaccination,booster shot,immunization", "injection,needle"),
            Glyph("first aid", "cross.case.fill", "first aid,hospital,emergency room", "medical,kit"),
            Glyph("love", "heart.fill", "therapy,therapist,counseling,date night,anniversary", "heart,valentine"),
            Glyph("health record", "heart.text.square.fill", "blood test,blood work,lab results", "medical,results"),
            Glyph("mental health", "brain.head.profile", "psychiatrist,psychologist,meditation", "mind,think,adhd"),
            Glyph("hearing", "ear.fill", "audiologist,hearing test", "ear"),
            Glyph("breathing", "lungs.fill", "pulmonologist,breathwork", "lungs,breathe"),
            Glyph("injury", "bandage.fill", "bandage,stitches", "wound,hurt"),
            Glyph("weight", "scalemass.fill", "weigh in", "scale,diet"),
            Glyph("accessibility", "figure.roll", "", "wheelchair,mobility"),
            Glyph("hotel or sleep", "bed.double.fill", "hotel,airbnb,bedtime,nap", "sleep,bed,rest"),
        ]),
        GlyphGroup(title: "Family & pets", glyphs: [
            Glyph("kids", "figure.and.child.holdinghands", "daycare,preschool,babysitter,playdate,school drop off,school pickup", "child,parent,family"),
            Glyph("family", "figure.2.and.child.holdinghands", "family dinner,family time,family visit", "parents,kids"),
            Glyph("baby", "teddybear.fill", "baby shower,nursery,diapers", "toy,infant"),
            Glyph("stroller", "stroller.fill", "", "baby,walk"),
            Glyph("pet", "pawprint.fill", "vet,groomer,pet food,kennel,litter box", "animal,paw"),
            Glyph("dog", "dog.fill", "dog,puppy,dog walk", "pet"),
            Glyph("cat", "cat.fill", "cat,kitten", "pet"),
            Glyph("bird", "bird.fill", "bird,birdseed", "pet"),
            Glyph("fish", "fish.fill", "aquarium,fishing,fish tank", "pet,seafood"),
            Glyph("rabbit", "hare.fill", "rabbit,bunny", "pet,fast"),
            Glyph("turtle", "tortoise.fill", "turtle,tortoise", "pet,slow"),
            Glyph("reptile", "lizard.fill", "lizard,gecko", "pet"),
            Glyph("bugs", "ladybug.fill", "exterminator,pest control", "insect,bug"),
            Glyph("friends", "figure.2.arms.open", "", "people,hug"),
            Glyph("person", "person.fill", "", "someone,contact"),
            Glyph("group", "person.3.fill", "team lunch,all hands,town hall", "crowd,people,team"),
        ]),
        GlyphGroup(title: "Food & drink", glyphs: [
            Glyph("meal", "fork.knife", "lunch,dinner,breakfast,brunch,restaurant,potluck", "food,eat"),
            Glyph("cooking", "frying.pan.fill", "cook,cooking,meal prep", "pan,kitchen"),
            Glyph("baking", "oven.fill", "bake,baking,sourdough", "oven"),
            Glyph("fridge", "refrigerator.fill", "fridge,defrost", "food,kitchen"),
            Glyph("coffee", "cup.and.saucer.fill", "coffee,tea,cafe", "drink,espresso"),
            Glyph("mug", "mug.fill", "hot chocolate,cocoa", "drink,beer"),
            Glyph("drinks", "wineglass.fill", "drinks,happy hour,wine,cocktails", "bar,drink"),
            Glyph("water bottle", "waterbottle.fill", "hydrate", "water,drink"),
            Glyph("birthday", "birthday.cake.fill", "birthday,bday,cake", "party"),
            Glyph("vegetables", "carrot.fill", "vegetables,farmers market,csa", "carrot,food,diet"),
            Glyph("takeout", "takeoutbag.and.cup.and.straw.fill", "takeout,doordash", "fast food,delivery"),
            Glyph("popcorn", "popcorn.fill", "popcorn", "snack,cinema"),
            Glyph("groceries", "cart.fill", "groceries,grocery,costco,supermarket", "shopping,food"),
            Glyph("basket", "basket.fill", "", "market,shopping,picnic"),
        ]),
        GlyphGroup(title: "Home & chores", glyphs: [
            Glyph("home", "house.fill", "house,apartment,lease,smoke alarm", "home"),
            Glyph("keys", "key.fill", "keys,locksmith,spare key", "lock"),
            Glyph("lock", "lock.fill", "password,locks", "security"),
            Glyph("laundry", "washer.fill", "laundry,washing machine", "wash,clothes"),
            Glyph("dryer", "dryer.fill", "dryer,dryer vent", "laundry"),
            Glyph("dishes", "dishwasher.fill", "dishes,dishwasher", "kitchen"),
            Glyph("clothes", "tshirt.fill", "dry cleaning,dry cleaner,clothes,uniform,tailor", "shirt,laundry"),
            Glyph("shoes", "shoe.fill", "shoes,cobbler", "sneakers"),
            Glyph("trash", "trash.fill", "trash,garbage,recycling,compost,bins", "waste"),
            Glyph("plants", "leaf.fill", "plants,garden,gardening,lawn,ficus,basil,mow,mower,rake,repot,water the ficus", "leaf,yard"),
            Glyph("trees", "tree.fill", "christmas tree,tree trimming,arborist", "yard,forest"),
            Glyph("flowers", "camera.macro", "flowers,florist,bouquet", "flower"),
            Glyph("repair", "wrench.and.screwdriver.fill", "repair,plumber,electrician,maintenance,faucet,handyman", "fix,tools"),
            Glyph("building", "hammer.fill", "hammer,carpentry,woodworking,renovation", "build,tools,diy"),
            Glyph("assembly", "screwdriver.fill", "assemble,screwdriver", "tools"),
            Glyph("painting walls", "paintbrush.pointed.fill", "repaint,paint the", "paint,brush"),
            Glyph("light", "lightbulb.fill", "lightbulb,light bulb,brainstorm", "idea,lamp"),
            Glyph("desk lamp", "lamp.desk.fill", "", "light,study"),
            Glyph("fan", "fan.fill", "ceiling fan,hvac,air filter", "cooling"),
            Glyph("heating", "heater.vertical.fill", "heater,furnace,boiler,radiator", "heat"),
            Glyph("air conditioning", "air.conditioner.horizontal.fill", "air conditioning,ac service", "cooling"),
            Glyph("water supply", "spigot.fill", "water bill,sprinklers,hose", "tap,plumbing"),
            Glyph("water", "drop.fill", "water filter,humidifier", "drop,liquid"),
            Glyph("fire", "flame.fill", "fireplace,chimney,bonfire,campfire", "fire,hot"),
            Glyph("bath", "bathtub.fill", "bath,bathtub", "bathroom"),
            Glyph("shower", "shower.fill", "shower", "bathroom"),
            Glyph("toilet", "toilet.fill", "toilet", "bathroom"),
            Glyph("furniture", "sofa.fill", "couch,sofa,furniture", "living room"),
            Glyph("chair", "chair.fill", "chairs,office chair", "seat"),
            Glyph("table", "table.furniture.fill", "desk,dining table,coffee table", "furniture"),
            Glyph("windows", "window.vertical.closed", "wash the windows,clean windows,window cleaning,blinds,curtains", "window"),
            Glyph("door", "door.left.hand.closed", "front door,garage door", "entry"),
            Glyph("cleaning", "bubbles.and.sparkles.fill", "cleaning,deep clean,cleaners,housekeeper,vacuum", "clean,tidy,sparkle"),
            Glyph("package", "shippingbox.fill", "package,parcel,usps,fedex,shipping,postcards,post office", "box,delivery,mail"),
            Glyph("storage", "archivebox.fill", "storage,declutter", "box,archive"),
        ]),
        GlyphGroup(title: "Errands", glyphs: [
            Glyph("shopping", "bag.fill", "shopping,mall,target run", "bag,store"),
            Glyph("gift", "gift.fill", "gift,gifts", "present"),
            Glyph("store", "storefront.fill", "hardware store,pharmacy pickup", "shop,market"),
            Glyph("sale", "tag.fill", "garage sale,yard sale", "price,label"),
            Glyph("returns", "barcode", "", "scan,code"),
            Glyph("email", "envelope.fill", "email,inbox,newsletter", "mail,letter"),
            Glyph("letters", "mail.stack.fill", "mail,letters,thank you notes", "post"),
            Glyph("haircut", "scissors", "haircut,barber,salon", "cut,hair"),
            Glyph("hair care", "comb.fill", "hair color,hair appointment", "hair,styling"),
            Glyph("beauty", "sparkles", "manicure,pedicure,facial,spa,nails", "shine,special"),
            Glyph("fun", "face.smiling.fill", "", "smile,happy"),
            Glyph("volunteering", "hand.raised.fill", "volunteer,volunteering", "hand,help,stop"),
            Glyph("official", "checkmark.seal.fill", "notary,certification", "verified,approve"),
            Glyph("id", "person.text.rectangle.fill", "drivers license,renew license,id card", "identity,badge"),
            Glyph("signature", "signature", "signature,sign lease", "sign"),
        ]),
        GlyphGroup(title: "Money", glyphs: [
            Glyph("payment", "creditcard.fill", "bill,bills,invoice,rent,payment,tuition", "card,pay"),
            Glyph("money", "dollarsign.circle.fill", "budget,payroll,reimbursement,taxes,tax,expenses", "cash,finance"),
            Glyph("cash", "banknote.fill", "atm,cash,allowance", "money"),
            Glyph("bank", "building.columns.fill", "bank,mortgage,courthouse,jury duty", "court,government,museum"),
            Glyph("investing", "chart.line.uptrend.xyaxis", "investing,investment,401k,retirement,stocks", "finance,growth"),
            Glyph("interest", "percent", "interest rate,refinance", "percent,discount"),
            Glyph("wallet", "wallet.pass.fill", "", "tickets,pass"),
            Glyph("legal", "scroll.fill", "last will,living will,estate planning", "document,law"),
            Glyph("insurance", "shield.fill", "insurance", "protect,security"),
            Glyph("checklist", "list.bullet.clipboard.fill", "checklist,inventory", "list,clipboard"),
        ]),
        GlyphGroup(title: "Travel", glyphs: [
            Glyph("car", "car.fill", "car,carpool,parking,dmv,oil change,mechanic", "drive,vehicle"),
            Glyph("fuel", "fuelpump.fill", "fuel,gasoline,gas station", "gas"),
            Glyph("charging", "bolt.car.fill", "charge the car,ev charging", "electric,car"),
            Glyph("road trip", "car.side.fill", "road trip,car wash,car rental", "drive"),
            Glyph("driving lesson", "steeringwheel", "driving lesson,drivers ed,road test", "drive"),
            Glyph("bus", "bus.fill", "bus", "transit"),
            Glyph("train", "tram.fill", "tram,light rail,metro,subway", "transit,rail"),
            Glyph("rail", "train.side.front.car", "amtrak,train ride", "rail"),
            Glyph("ferry", "ferry.fill", "ferry,cruise", "boat,ship"),
            Glyph("sailing", "sailboat.fill", "sailing,sailboat", "boat"),
            Glyph("flight", "airplane", "flight,flights,airport,airplane,tsa", "plane,travel,fly"),
            Glyph("departure", "airplane.departure", "fly to,departure", "leave,takeoff"),
            Glyph("arrival", "airplane.arrival", "arrival,arrives,lands", "land"),
            Glyph("luggage", "suitcase.fill", "suitcase,luggage,packing list", "bag,trip"),
            Glyph("trip", "suitcase.rolling.fill", "business trip", "travel"),
            Glyph("vacation", "beach.umbrella.fill", "vacation,beach,pto,holiday", "sun,off"),
            Glyph("map", "map.fill", "itinerary", "directions,route"),
            Glyph("place", "mappin.and.ellipse", "", "location,pin,address"),
            Glyph("abroad", "globe.americas.fill", "passport,visa", "world,international,earth"),
            Glyph("camping", "tent.fill", "camping,campsite", "tent,outdoors"),
            Glyph("mountains", "mountain.2.fill", "mountains,climbing trip", "hill,outdoors"),
            Glyph("sightseeing", "binoculars.fill", "birdwatching,birding,sightseeing", "look,search"),
            Glyph("scooter", "scooter", "scooter", "ride"),
            Glyph("moving", "truck.box.fill", "movers,moving truck,moving day", "truck,delivery"),
        ]),
        GlyphGroup(title: "Sports & fitness", glyphs: [
            Glyph("running", "figure.run", "running,jog,jogging,5k,10k,marathon", "run,exercise"),
            Glyph("walk", "figure.walk", "walk the,go for a walk", "steps,walking"),
            Glyph("workout", "dumbbell.fill", "gym,workout,lifting,weights,crossfit", "exercise,strength"),
            Glyph("strength training", "figure.strengthtraining.traditional", "strength training,deadlift,squats", "barbell"),
            Glyph("gymnastics", "figure.gymnastics", "gymnastics", "tumbling"),
            Glyph("swimming", "figure.pool.swim", "swim,swimming,pool practice", "water"),
            Glyph("dance", "figure.dance", "dance,ballet,dancing", "move"),
            Glyph("yoga", "figure.yoga", "yoga", "stretch"),
            Glyph("pilates", "figure.pilates", "pilates", "core"),
            Glyph("spin class", "figure.indoor.cycle", "spin class,peloton", "bike"),
            Glyph("bike", "bicycle", "bike,biking,cycling", "ride"),
            Glyph("hiking", "figure.hiking", "hike,hiking", "trail"),
            Glyph("climbing", "figure.climbing", "climbing,bouldering", "wall"),
            Glyph("skating", "figure.skating", "skating,ice rink", "ice"),
            Glyph("skiing", "figure.skiing.downhill", "ski,skiing", "snow"),
            Glyph("snowboarding", "figure.snowboarding", "snowboarding,snowboard", "snow"),
            Glyph("rowing", "figure.rower", "rowing,crew practice", "boat"),
            Glyph("surfing", "figure.surfing", "surfing,surf", "wave"),
            Glyph("martial arts", "figure.martial.arts", "karate,taekwondo,judo,jiu jitsu", "fight"),
            Glyph("boxing", "figure.boxing", "boxing", "fight,punch"),
            Glyph("fencing", "figure.fencing", "fencing", "sword"),
            Glyph("archery", "figure.archery", "archery", "bow"),
            Glyph("horse riding", "figure.equestrian.sports", "horse,riding lesson,equestrian", "pony"),
            Glyph("soccer", "soccerball", "soccer", "football,ball"),
            Glyph("basketball", "basketball.fill", "basketball", "ball,hoops"),
            Glyph("baseball", "baseball.fill", "baseball,t ball,softball", "ball"),
            Glyph("football", "football.fill", "football", "ball"),
            Glyph("volleyball", "volleyball.fill", "volleyball", "ball"),
            Glyph("tennis", "tennis.racket", "tennis", "racket"),
            Glyph("tennis ball", "tennisball.fill", "pickleball", "racket"),
            Glyph("hockey", "hockey.puck.fill", "hockey", "ice"),
            Glyph("golf", "figure.golf", "golf,tee time", "club"),
            Glyph("bowling", "figure.bowling", "bowling", "alley"),
            Glyph("competition", "trophy.fill", "tournament,competition,championship", "award,win,prize"),
            Glyph("award", "medal.fill", "awards,medal ceremony", "prize"),
            Glyph("game", "sportscourt.fill", "home game,away game", "field,court,match"),
            Glyph("timer", "stopwatch.fill", "swim meet,track meet", "time,race"),
            Glyph("race", "flag.checkered", "race day,fun run", "finish"),
        ]),
        GlyphGroup(title: "Work & school", glyphs: [
            Glyph("meeting", "person.2.fill", "meeting,1:1,one on one,standup,sync,huddle,office hours", "people,chat"),
            Glyph("presentation", "person.wave.2.fill", "presentation,keynote,defense,lecture", "talk,speak"),
            Glyph("video call", "web.camera.fill", "zoom,video call,webinar,facetime", "meet,camera"),
            Glyph("phone call", "phone.fill", "phone", "call"),
            Glyph("work", "briefcase.fill", "interview,job fair,career fair", "job,business,office"),
            Glyph("office", "building.2.fill", "site visit,office move", "company,work,campus"),
            Glyph("class", "graduationcap.fill", "class,course,seminar,school,exam,quiz,graduation,midterm,midterms,homework,commencement", "study,university"),
            Glyph("reading", "book.fill", "reading,library,book club,journal club", "book,study"),
            Glyph("library", "books.vertical.fill", "literature review,bibliography", "books,shelf"),
            Glyph("writing", "pencil.and.outline", "writing,draft,manuscript,essay,revisions", "write,edit"),
            Glyph("pencil", "pencil", "tutoring,tutor", "write,edit"),
            Glyph("annotating", "highlighter", "proofread,annotate", "mark,edit"),
            Glyph("document", "doc.text.fill", "report,paperwork,application,contract,proposal,syllabus", "file,paper"),
            Glyph("folder", "folder.fill", "portfolio", "files"),
            Glyph("attachment", "paperclip", "", "attach,clip"),
            Glyph("data", "chart.bar.fill", "analysis,data,dashboard,metrics", "chart,stats"),
            Glyph("survey", "chart.pie.fill", "survey,poll results", "chart"),
            Glyph("math", "function", "math,statistics,calculus,algebra", "equation"),
            Glyph("science", "atom", "physics,chemistry,science", "research"),
            Glyph("lab", "testtube.2", "lab,experiment", "test,science"),
            Glyph("research", "flask.fill", "research", "science,chemistry"),
            Glyph("computer", "laptopcomputer", "laptop,computer,software,deploy,coding", "code,tech"),
            Glyph("desktop", "desktopcomputer", "it support", "computer,screen"),
            Glyph("server", "server.rack", "server,backup,backups", "hosting,data"),
            Glyph("terminal", "terminal.fill", "hotfix", "code,shell"),
            Glyph("bug", "ant.fill", "bug fix,debugging", "error"),
            Glyph("printing", "printer.fill", "print,printing,printer", "paper"),
            Glyph("calendar", "calendar", "schedule review,calendar", "date,plan"),
            Glyph("deadline", "clock.fill", "deadline,due date", "time,late"),
            Glyph("alarm", "alarm.fill", "wake up,alarm", "morning,clock"),
            Glyph("waiting", "hourglass", "waiting on", "time"),
            Glyph("goals", "target", "goals,okrs,planning retreat", "aim,focus"),
            Glyph("done", "checkmark.circle.fill", "", "check,complete"),
            Glyph("announcement", "megaphone.fill", "announcement,campaign,marketing", "promote,shout"),
            Glyph("news", "newspaper.fill", "newspaper,press release", "article,media"),
            Glyph("website", "globe", "website,domain renewal", "web,internet"),
        ]),
        GlyphGroup(title: "Fun & hobbies", glyphs: [
            Glyph("music", "music.note", "music,concert,piano,violin,guitar,choir", "song"),
            Glyph("singing", "music.mic", "karaoke,singing,voice lesson", "microphone"),
            Glyph("piano", "pianokeys", "piano lesson", "keyboard,music"),
            Glyph("band", "guitars.fill", "band practice,guitar lesson", "music"),
            Glyph("listening", "headphones", "podcast", "audio"),
            Glyph("theatre", "theatermasks.fill", "theater,theatre,musical,rehearsal", "play,drama"),
            Glyph("movie", "film.fill", "movie,cinema", "film"),
            Glyph("tv", "tv.fill", "season finale", "show,television"),
            Glyph("games", "gamecontroller.fill", "game night,gaming", "play,video game"),
            Glyph("board games", "dice.fill", "board games,dnd,dungeons", "dice,play"),
            Glyph("puzzle", "puzzlepiece.fill", "puzzle,escape room", "piece"),
            Glyph("cards", "suit.spade.fill", "poker,card game", "cards"),
            Glyph("photos", "camera.fill", "photos,photoshoot,photo session", "camera,picture"),
            Glyph("art", "paintbrush.fill", "art,painting,pottery,drawing", "craft,paint"),
            Glyph("design", "paintpalette.fill", "art class,art show", "color,paint"),
            Glyph("tickets", "ticket.fill", "tickets,museum,exhibit,zoo", "event,admission"),
            Glyph("bookshop", "books.vertical", "bookstore", "books"),
        ]),
        GlyphGroup(title: "Events", glyphs: [
            Glyph("party", "party.popper.fill", "party,celebration,wedding,reunion", "celebrate"),
            Glyph("balloons", "balloon.2.fill", "kids party,balloons", "birthday,party"),
            Glyph("fireworks", "fireworks", "fireworks,new years eve", "celebrate"),
            Glyph("special", "crown.fill", "coronation", "royal,vip"),
            Glyph("star", "star.fill", "", "favorite,important"),
            Glyph("flag", "flag.fill", "election,early voting,vote", "milestone,important"),
            Glyph("ballot", "checkmark.square.fill", "ballot", "vote"),
            Glyph("ceremony", "hands.clap.fill", "ceremony,recital", "applause"),
            Glyph("church", "cross.fill", "church,sunday mass", "religion,service"),
            Glyph("night", "moon.stars.fill", "full moon,stargazing,sleepover", "moon,evening"),
            Glyph("sunny", "sun.max.fill", "sunrise,summer camp", "sun,day"),
            Glyph("winter", "snowflake", "snow,first frost", "cold,freeze"),
            Glyph("holidays", "gift.circle.fill", "christmas,hanukkah", "present,season"),
            Glyph("urgent", "exclamationmark.triangle.fill", "", "warning,alert,important"),
            Glyph("reminder", "bell.fill", "", "alert,notify"),
            Glyph("pinned", "pin.fill", "", "note,important"),
            Glyph("bookmark", "bookmark.fill", "", "save"),
        ]),
        GlyphGroup(title: "Nature", glyphs: [
            Glyph("rain", "cloud.rain.fill", "gutters", "weather,storm"),
            Glyph("snowfall", "cloud.snow.fill", "snow removal,shovel snow", "weather"),
            Glyph("wind", "wind", "leaf blower", "weather,air"),
            Glyph("temperature", "thermometer.medium", "fever,sick day", "weather,sick,thermometer"),
            Glyph("umbrella", "umbrella.fill", "", "rain,weather"),
            Glyph("evening", "sunset.fill", "sunset", "dusk"),
            Glyph("lake", "water.waves", "lake day,kayak,kayaking,canoe", "water,swim"),
        ]),
    ]
    static let all = groups.flatMap(\.glyphs)

    /// Whether every word typed starts some word this icon is known by.
    func matches(_ search: String) -> Bool {
        let typed = Glyphs.words(search)
        return typed.allSatisfy { word in searchWords.contains { $0.hasPrefix(word) } }
    }
}

struct GlyphGroup: Identifiable {
    let title: String
    var glyphs: [Glyph]
    var id: String { title }

    /// The groups with only the icons that match, without the empty ones.
    static func matching(_ search: String) -> [GlyphGroup] {
        let typed = Glyphs.words(search)
        guard !typed.isEmpty else { return Glyph.groups }
        return Glyph.groups.compactMap { group in
            let groupWords = Glyphs.words(group.title)
            var group = group
            group.glyphs = group.glyphs.filter { glyph in
                let known = groupWords + glyph.searchWords
                return typed.allSatisfy { word in known.contains { $0.hasPrefix(word) } }
            }
            return group.glyphs.isEmpty ? nil : group
        }
    }
}

/// A choice the person made. The title is the key; this is all a sync would need to send.
struct GlyphChoice: Codable, Equatable {
    /// A symbol name, "" for no icon, or nil to go back to automatic.
    var symbol: String?
    var updatedAt: Date
}

@MainActor
final class Glyphs: ObservableObject {
    static let shared = Glyphs()

    /// By `key(title)`.
    @Published private(set) var choices: [String: GlyphChoice] = Glyphs.load("glyphChoices") ?? [:]
    /// The symbols last picked here, newest first.
    @Published private(set) var recents: [String] = UserDefaults.standard.stringArray(forKey: "glyphRecents") ?? []
    /// Memoized results for `symbol(for:)`, cleared whenever `choices` changes.
    private var symbolCache: [String: String?] = [:]

    /// The icon for a title, if any.
    func symbol(for title: String) -> String? {
        if let cached = symbolCache[title] { return cached }
        let words = Self.words(title)
        let key = words.joined(separator: " ")
        let result: String?
        if key.isEmpty || key == "untitled" {
            result = nil
        } else if let chosen = choice(words, key) {
            result = chosen.isEmpty ? nil : chosen
        } else {
            result = Self.ruled(words)
        }
        symbolCache[title] = result
        return result
    }

    /// Pass "" for no icon, or nil for automatic.
    func choose(_ symbol: String?, for title: String) {
        let key = Self.key(title)
        guard !key.isEmpty else { return }
        choices[key] = GlyphChoice(symbol: symbol, updatedAt: .now)
        symbolCache.removeAll()
        Self.save(choices, "glyphChoices")
    }

    /// A choice made in a picker on this device, so it also counts as recently used.
    func pick(_ symbol: String?, for title: String) {
        choose(symbol, for: title)
        guard let symbol, !symbol.isEmpty else { return }
        recents = Array(([symbol] + recents.filter { $0 != symbol }).prefix(12))
        UserDefaults.standard.set(recents, forKey: "glyphRecents")
    }

    /// True if the person picked something for this exact title.

    // MARK: The person's choices, carried over to similar titles

    private func choice(_ words: [String], _ key: String) -> String? {
        if let exact = choices[key]?.symbol { return exact }
        return choices
            .filter { other, choice in
                guard let symbol = choice.symbol else { return false }
                let theirs = other.split(separator: " ").map(String.init)
                switch Self.subject(theirs, symbol) {
                case .action(let action): return Self.action(words) == action
                case .topic(let topic): return Self.contains(words, topic)
                case nil: return false
                }
            }
            .max { $0.value.updatedAt < $1.value.updatedAt }?.value.symbol
    }

    private enum Subject { case action(String), topic(String) }

    /// What a choice was about. A car on "Pick up Tolora" is about picking up, not about Tolora;
    /// a gymnast on "Tolora gymnastics" is about gymnastics.
    private static func subject(_ words: [String], _ symbol: String) -> Subject? {
        let topics = topics(in: words)
        // The icon fits a word in the title, so that word is what was meant.
        if let fitting = topics.first(where: { $0.symbol == symbol }) { return .topic(fitting.word) }
        if let action = action(words) { return .action(action) }
        if let topic = topics.last { return .topic(topic.word) }
        // In English the last word is usually what the thing is.
        return words.last { $0.count > 2 && !filler.contains($0) }.map(Subject.topic)
    }

    private static let filler: Set = ["the", "and", "for", "with", "from", "our", "your", "today", "tomorrow"]
    private static let phrasal: Set = ["pick up", "drop off", "sign up", "follow up", "check in", "check out",
                                       "set up", "clean up", "call back"]
    /// Verbs a title starts with. The symbol is only for those that say enough on their own.
    private static let verbs: [String: String?] = [
        "pick up": "car.fill", "drop off": "car.fill", "call": "phone.fill", "call back": "phone.fill",
        "text": nil, "email": "envelope.fill", "buy": "cart.fill", "order": "bag.fill", "pay": "creditcard.fill",
        "send": nil, "submit": nil, "review": nil, "write": "pencil.and.outline", "read": "book.fill",
        "book": nil, "schedule": nil, "renew": nil, "return": nil, "clean": nil, "clean up": nil, "fix": nil,
        "cancel": nil, "sign": nil, "sign up": nil, "follow up": nil, "check": nil, "check in": nil,
        "check out": nil, "set up": nil, "pack": nil, "file": nil, "finish": nil, "prep": nil, "plan": nil,
        "meet": "person.2.fill", "visit": nil, "water": nil, "feed": nil, "walk": nil, "wash": nil,
        "take": nil, "make": nil, "get": nil, "update": nil, "ask": nil,
    ]

    private static func action(_ words: [String]) -> String? {
        let two = words.prefix(2).joined(separator: " ")
        if phrasal.contains(two) { return two }
        return words.first.flatMap { verbs[$0] == nil ? nil : $0 }
    }

    // MARK: Plain rules

    private static let general: Set = ["class", "course", "school", "meeting", "sync", "party"]

    /// A word for a thing wins over the verb: "Call the dentist" is about the dentist.
    private static func ruled(_ words: [String]) -> String? {
        // The longest match wins, so "dry cleaning" beats a single word. A word for the kind of
        // occasion only counts when nothing else does: "Yoga class" is about yoga.
        let found = topics(in: words)
        let specific = found.filter { !general.contains($0.word) }
        if let best = (specific.isEmpty ? found : specific).max(by: { $0.word.count < $1.word.count }) { return best.symbol }
        return action(words).flatMap { verbs[$0] ?? nil }
    }

    /// Every word rule, by its words as a title would have them.
    private static let index = Dictionary(Glyph.all.flatMap { glyph in
        glyph.words.map { (key($0), glyph.symbol) }
    }, uniquingKeysWith: { first, _ in first })

    /// The rule words found in a title, in the order they appear. Rules are up to three words.
    private static func topics(in words: [String]) -> [(word: String, symbol: String)] {
        words.indices.flatMap { start in
            (start..<min(start + 3, words.count)).compactMap { end in
                let phrase = words[start...end].joined(separator: " ")
                return index[phrase].map { (word: phrase, symbol: $0) }
            }
        }
    }

    private static func contains(_ words: [String], _ phrase: String) -> Bool {
        (" " + words.joined(separator: " ") + " ").contains(" " + self.words(phrase).joined(separator: " ") + " ")
    }

    /// Lower case words without dates and times, so "Standup 12/3" and "standup" are the same.
    nonisolated static func words(_ title: String) -> [String] {
        title.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.contains(where: \.isLetter) || $0 == "1" }
    }
    nonisolated static func key(_ title: String) -> String { words(title).joined(separator: " ") }

    // MARK: Saving

    private static func load<T: Decodable>(_ key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private static func save<T: Encodable>(_ value: T, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
