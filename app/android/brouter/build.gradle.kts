// BRouter's routing core (MIT, https://github.com/abrensch/brouter, tag v1.7.10, commit
// 4d2639af77ea5ed9c30d3e400764eb6f9e8522da), copied unchanged: brouter-core, -codec,
// -expressions, -mapaccess and -util. Plain Java with no network use; it reads routing data
// files and profiles from the folders the app gives it. See README.md and docs/adr/0010.
plugins {
    `java-library`
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

tasks.withType<JavaCompile>().configureEach {
    options.encoding = "UTF-8"
    // Its own code, as it is: no warnings to fix here.
    options.compilerArgs.add("-nowarn")
}
