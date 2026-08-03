//
//  main.swift
//  munkitester
//
//  Created by Greg Neagle on 6/25/24.
//

// this is a temporary target to use to test things

import Foundation
import Cocoa

let dmgPath = "/Users/Shared/code/diskimage_experiments/hfs_with_eula.dmg"
print(dmgHasSLA(dmgPath))
let mountPoint = try mountdmg(dmgPath)
print(mountPoint)
print(try FileManager.default.contentsOfDirectory(atPath: mountPoint))
try unmountdmg(mountPoint)
