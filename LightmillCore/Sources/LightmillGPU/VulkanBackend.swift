#if canImport(CVulkan)
import Foundation
import CVulkan

/// Vulkan implementation of `GPUBackend`, for Linux (development and tests, including on
/// Mesa's lavapipe CPU driver when there's no GPU).
///
/// Kept deliberately simple: every buffer lives in host-visible, coherent memory and is
/// mapped for its whole life; all queued kernels go into one command buffer with a full
/// compute barrier between dispatches; `flush` submits and waits.
public final class VulkanBackend: GPUBackend {
    /// Owns the instance and device. Buffers hold it too, so the device outlives every
    /// buffer whatever order things are released in.
    final class DeviceHandle {
        let instance: VkInstance
        var device: VkDevice!

        init(instance: VkInstance) { self.instance = instance }

        deinit {
            if let device {
                vkDeviceWaitIdle(device)
                vkDestroyDevice(device, nil)
            }
            vkDestroyInstance(instance, nil)
        }
    }

    final class Buffer: GPUBuffer {
        let buffer: VkBuffer
        let memory: VkDeviceMemory
        let mapped: UnsafeMutableRawPointer
        let byteCount: Int
        let handle: DeviceHandle

        init(buffer: VkBuffer, memory: VkDeviceMemory, mapped: UnsafeMutableRawPointer, byteCount: Int, handle: DeviceHandle) {
            self.buffer = buffer; self.memory = memory; self.mapped = mapped; self.byteCount = byteCount; self.handle = handle
        }

        deinit {
            vkUnmapMemory(handle.device, memory)
            vkDestroyBuffer(handle.device, buffer, nil)
            vkFreeMemory(handle.device, memory, nil)
        }
    }

    struct Pipeline {
        let pipeline: VkPipeline
        let layout: VkPipelineLayout
        let setLayout: VkDescriptorSetLayout
    }

    let handle: DeviceHandle
    var instance: VkInstance { handle.instance }
    var device: VkDevice { handle.device }
    let physicalDevice: VkPhysicalDevice
    let queue: VkQueue
    let commandPool: VkCommandPool
    let descriptorPool: VkDescriptorPool
    let fence: VkFence
    let memoryType: UInt32
    public let deviceName: String
    private var pipelines: [GPUKernel: Pipeline] = [:]
    private var commandBuffer: VkCommandBuffer?
    private var dispatchesInBatch = 0
    /// The buffers queued work uses, released after `flush`: like Metal's command buffers,
    /// so a caller can let go of a buffer as soon as it has queued the work.
    private var inFlight: [Buffer] = []

    static let maxSetsPerBatch: UInt32 = 1024

    public init() throws {
        // Instance
        var appInfo = VkApplicationInfo()
        appInfo.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO
        appInfo.apiVersion = (1 << 22) | (2 << 12)  // Vulkan 1.2
        var instance: VkInstance?
        let rc = withUnsafePointer(to: &appInfo) { app -> VkResult in
            var info = VkInstanceCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
            info.pApplicationInfo = app
            return vkCreateInstance(&info, nil, &instance)
        }
        guard rc == VK_SUCCESS, let instance else { throw GPUError("vkCreateInstance failed (\(rc.rawValue))") }
        let handle = DeviceHandle(instance: instance)
        self.handle = handle

        // Physical device: prefer a real GPU, accept a CPU implementation (lavapipe).
        var count: UInt32 = 0
        vkEnumeratePhysicalDevices(instance, &count, nil)
        var devices = [VkPhysicalDevice?](repeating: nil, count: Int(count))
        vkEnumeratePhysicalDevices(instance, &count, &devices)
        var chosen: (VkPhysicalDevice, UInt32, String)?
        var chosenRank = Int.max
        for case let pd? in devices {
            var props = VkPhysicalDeviceProperties()
            vkGetPhysicalDeviceProperties(pd, &props)
            guard props.apiVersion >= appInfo.apiVersion else { continue }
            var qCount: UInt32 = 0
            vkGetPhysicalDeviceQueueFamilyProperties(pd, &qCount, nil)
            var families = [VkQueueFamilyProperties](repeating: VkQueueFamilyProperties(), count: Int(qCount))
            vkGetPhysicalDeviceQueueFamilyProperties(pd, &qCount, &families)
            guard let family = families.firstIndex(where: { $0.queueFlags & VK_QUEUE_COMPUTE_BIT.rawValue != 0 }) else { continue }
            let rank: Int
            switch props.deviceType {
            case VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU: rank = 0
            case VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU: rank = 1
            case VK_PHYSICAL_DEVICE_TYPE_CPU: rank = 3
            default: rank = 2
            }
            if rank < chosenRank {
                let name = withUnsafeBytes(of: props.deviceName) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
                chosen = (pd, UInt32(family), name)
                chosenRank = rank
            }
        }
        guard let (pd, family, name) = chosen else {
            throw GPUError("no Vulkan 1.2 device with a compute queue")
        }
        physicalDevice = pd
        deviceName = name

        // Logical device and queue
        var priority: Float = 1
        var device: VkDevice?
        let drc = withUnsafePointer(to: &priority) { prio -> VkResult in
            var queueInfo = VkDeviceQueueCreateInfo()
            queueInfo.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO
            queueInfo.queueFamilyIndex = family
            queueInfo.queueCount = 1
            queueInfo.pQueuePriorities = prio
            return withUnsafePointer(to: &queueInfo) { q in
                var info = VkDeviceCreateInfo()
                info.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO
                info.queueCreateInfoCount = 1
                info.pQueueCreateInfos = q
                return vkCreateDevice(pd, &info, nil, &device)
            }
        }
        guard drc == VK_SUCCESS, let device else { throw GPUError("vkCreateDevice failed (\(drc.rawValue))") }
        handle.device = device
        var queue: VkQueue?
        vkGetDeviceQueue(device, family, 0, &queue)
        self.queue = queue!

        // Host-visible, coherent memory for everything.
        var memProps = VkPhysicalDeviceMemoryProperties()
        vkGetPhysicalDeviceMemoryProperties(pd, &memProps)
        let wanted = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT.rawValue | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT.rawValue
        let types = withUnsafeBytes(of: memProps.memoryTypes) { Array($0.bindMemory(to: VkMemoryType.self).prefix(Int(memProps.memoryTypeCount))) }
        guard let mt = types.firstIndex(where: { $0.propertyFlags & wanted == wanted }) else {
            throw GPUError("no host-visible coherent memory type")
        }
        memoryType = UInt32(mt)

        var poolInfo = VkCommandPoolCreateInfo()
        poolInfo.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO
        poolInfo.flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT.rawValue
        poolInfo.queueFamilyIndex = family
        var pool: VkCommandPool?
        guard vkCreateCommandPool(device, &poolInfo, nil, &pool) == VK_SUCCESS, let pool else { throw GPUError("vkCreateCommandPool failed") }
        commandPool = pool

        // Enough for every set in a batch to bind as many buffers as the widest kernel.
        let widest = UInt32(GPUKernel.allCases.map(\.bufferCount).max() ?? 4)
        var size = VkDescriptorPoolSize(type: VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, descriptorCount: Self.maxSetsPerBatch * widest)
        var dpool: VkDescriptorPool?
        let prc = withUnsafePointer(to: &size) { s -> VkResult in
            var info = VkDescriptorPoolCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO
            info.maxSets = Self.maxSetsPerBatch
            info.poolSizeCount = 1
            info.pPoolSizes = s
            return vkCreateDescriptorPool(device, &info, nil, &dpool)
        }
        guard prc == VK_SUCCESS, let dpool else { throw GPUError("vkCreateDescriptorPool failed") }
        descriptorPool = dpool

        var fenceInfo = VkFenceCreateInfo()
        fenceInfo.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO
        var fence: VkFence?
        guard vkCreateFence(device, &fenceInfo, nil, &fence) == VK_SUCCESS, let fence else { throw GPUError("vkCreateFence failed") }
        self.fence = fence
    }

    deinit {
        vkDeviceWaitIdle(device)
        inFlight.removeAll()
        for p in pipelines.values {
            vkDestroyPipeline(device, p.pipeline, nil)
            vkDestroyPipelineLayout(device, p.layout, nil)
            vkDestroyDescriptorSetLayout(device, p.setLayout, nil)
        }
        vkDestroyFence(device, fence, nil)
        vkDestroyDescriptorPool(device, descriptorPool, nil)
        vkDestroyCommandPool(device, commandPool, nil)
        // The device itself goes when the last buffer using it does (DeviceHandle).
    }

    // MARK: Buffers

    public func makeBuffer(byteCount: Int) throws -> GPUBuffer { try makeVulkanBuffer(byteCount: byteCount) }

    func makeVulkanBuffer(byteCount: Int) throws -> Buffer {
        var info = VkBufferCreateInfo()
        info.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO
        info.size = VkDeviceSize(max(byteCount, 16))
        info.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT.rawValue
        info.sharingMode = VK_SHARING_MODE_EXCLUSIVE
        var buffer: VkBuffer?
        guard vkCreateBuffer(device, &info, nil, &buffer) == VK_SUCCESS, let buffer else { throw GPUError("vkCreateBuffer failed") }
        var req = VkMemoryRequirements()
        vkGetBufferMemoryRequirements(device, buffer, &req)
        var alloc = VkMemoryAllocateInfo()
        alloc.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
        alloc.allocationSize = req.size
        alloc.memoryTypeIndex = memoryType
        var memory: VkDeviceMemory?
        guard vkAllocateMemory(device, &alloc, nil, &memory) == VK_SUCCESS, let memory else {
            vkDestroyBuffer(device, buffer, nil)
            throw GPUError("vkAllocateMemory failed (\(byteCount) bytes)")
        }
        vkBindBufferMemory(device, buffer, memory, 0)
        var mapped: UnsafeMutableRawPointer?
        guard vkMapMemory(device, memory, 0, VkDeviceSize(VK_WHOLE_SIZE), 0, &mapped) == VK_SUCCESS, let mapped else {
            throw GPUError("vkMapMemory failed")
        }
        return Buffer(buffer: buffer, memory: memory, mapped: mapped, byteCount: byteCount, handle: handle)
    }

    public func write(_ values: [Float], to buffer: GPUBuffer) {
        let b = buffer as! Buffer
        precondition(values.count * 4 <= b.byteCount, "write larger than buffer")
        values.withUnsafeBytes { b.mapped.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    }

    public func read(_ buffer: GPUBuffer, count: Int) -> [Float] {
        let b = buffer as! Buffer
        precondition(count * 4 <= b.byteCount, "read larger than buffer")
        return Array(UnsafeBufferPointer(start: b.mapped.assumingMemoryBound(to: Float.self), count: count))
    }

    public func readBytes(_ buffer: GPUBuffer, count: Int) -> [UInt8] {
        let b = buffer as! Buffer
        precondition(count <= b.byteCount, "read larger than buffer")
        return Array(UnsafeBufferPointer(start: b.mapped.assumingMemoryBound(to: UInt8.self), count: count))
    }

    // MARK: Pipelines

    func pipeline(_ kernel: GPUKernel) throws -> Pipeline {
        if let p = pipelines[kernel] { return p }
        let spirv = try Data(contentsOf: KernelResources.url(kernel, extension: "spv"))
        guard spirv.count % 4 == 0 else { throw GPUError("\(kernel.rawValue).spv is not SPIR-V") }
        let words = spirv.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }

        var module: VkShaderModule?
        let mrc = words.withUnsafeBufferPointer { code -> VkResult in
            var info = VkShaderModuleCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO
            info.codeSize = spirv.count
            info.pCode = code.baseAddress
            return vkCreateShaderModule(device, &info, nil, &module)
        }
        guard mrc == VK_SUCCESS, let module else { throw GPUError("vkCreateShaderModule failed for \(kernel.rawValue)") }
        defer { vkDestroyShaderModule(device, module, nil) }

        let bindings = (0..<kernel.bufferCount).map { i -> VkDescriptorSetLayoutBinding in
            var b = VkDescriptorSetLayoutBinding()
            b.binding = UInt32(i)
            b.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER
            b.descriptorCount = 1
            b.stageFlags = VK_SHADER_STAGE_COMPUTE_BIT.rawValue
            return b
        }
        var setLayout: VkDescriptorSetLayout?
        let src = bindings.withUnsafeBufferPointer { bp -> VkResult in
            var info = VkDescriptorSetLayoutCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO
            info.bindingCount = UInt32(bp.count)
            info.pBindings = bp.baseAddress
            return vkCreateDescriptorSetLayout(device, &info, nil, &setLayout)
        }
        guard src == VK_SUCCESS, let setLayout else { throw GPUError("vkCreateDescriptorSetLayout failed") }

        var layout: VkPipelineLayout?
        var setLayoutRef: VkDescriptorSetLayout? = setLayout
        let lrc = withUnsafePointer(to: &setLayoutRef) { sl -> VkResult in
            var info = VkPipelineLayoutCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO
            info.setLayoutCount = 1
            info.pSetLayouts = sl
            return vkCreatePipelineLayout(device, &info, nil, &layout)
        }
        guard lrc == VK_SUCCESS, let layout else { throw GPUError("vkCreatePipelineLayout failed") }

        var pipeline: VkPipeline?
        let prc = "main".withCString { entry -> VkResult in
            var stage = VkPipelineShaderStageCreateInfo()
            stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO
            stage.stage = VK_SHADER_STAGE_COMPUTE_BIT
            stage.module = module
            stage.pName = entry
            var info = VkComputePipelineCreateInfo()
            info.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO
            info.stage = stage
            info.layout = layout
            return vkCreateComputePipelines(device, nil, 1, &info, nil, &pipeline)
        }
        guard prc == VK_SUCCESS, let pipeline else { throw GPUError("vkCreateComputePipelines failed for \(kernel.rawValue)") }
        let p = Pipeline(pipeline: pipeline, layout: layout, setLayout: setLayout)
        pipelines[kernel] = p
        return p
    }

    // MARK: Work

    func beginIfNeeded() throws -> VkCommandBuffer {
        if let cb = commandBuffer { return cb }
        var info = VkCommandBufferAllocateInfo()
        info.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO
        info.commandPool = commandPool
        info.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY
        info.commandBufferCount = 1
        var cb: VkCommandBuffer?
        guard vkAllocateCommandBuffers(device, &info, &cb) == VK_SUCCESS, let cb else { throw GPUError("vkAllocateCommandBuffers failed") }
        var begin = VkCommandBufferBeginInfo()
        begin.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO
        begin.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT.rawValue
        vkBeginCommandBuffer(cb, &begin)
        commandBuffer = cb
        dispatchesInBatch = 0
        return cb
    }

    func barrier(_ cb: VkCommandBuffer, dst: VkPipelineStageFlagBits, dstAccess: VkAccessFlagBits) {
        var mb = VkMemoryBarrier()
        mb.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER
        mb.srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT.rawValue | VK_ACCESS_HOST_WRITE_BIT.rawValue
        mb.dstAccessMask = dstAccess.rawValue
        vkCmdPipelineBarrier(cb, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT.rawValue | VK_PIPELINE_STAGE_HOST_BIT.rawValue,
                             dst.rawValue, 0, 1, &mb, 0, nil, 0, nil)
    }

    public func encode(_ kernel: GPUKernel, buffers: [GPUBuffer], params: [Float], width: Int, height: Int) throws {
        precondition(buffers.count + 1 == kernel.bufferCount, "\(kernel.rawValue) takes \(kernel.bufferCount - 1) buffers")
        if dispatchesInBatch >= Int(Self.maxSetsPerBatch) { try flush() }
        let p = try pipeline(kernel)
        let paramBuffer = try makeVulkanBuffer(byteCount: params.count * 4)
        write(params, to: paramBuffer)

        var set: VkDescriptorSet?
        var setLayout: VkDescriptorSetLayout? = p.setLayout
        let arc = withUnsafePointer(to: &setLayout) { sl -> VkResult in
            var info = VkDescriptorSetAllocateInfo()
            info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO
            info.descriptorPool = descriptorPool
            info.descriptorSetCount = 1
            info.pSetLayouts = sl
            return vkAllocateDescriptorSets(device, &info, &set)
        }
        guard arc == VK_SUCCESS, let set else { throw GPUError("vkAllocateDescriptorSets failed (\(arc.rawValue))") }

        let all = buffers.map { $0 as! Buffer } + [paramBuffer]
        inFlight += all
        let infos = all.map { VkDescriptorBufferInfo(buffer: $0.buffer, offset: 0, range: VkDeviceSize(VK_WHOLE_SIZE)) }
        infos.withUnsafeBufferPointer { ip in
            let writes = (0..<all.count).map { i -> VkWriteDescriptorSet in
                var w = VkWriteDescriptorSet()
                w.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET
                w.dstSet = set
                w.dstBinding = UInt32(i)
                w.descriptorCount = 1
                w.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER
                w.pBufferInfo = ip.baseAddress! + i
                return w
            }
            writes.withUnsafeBufferPointer { vkUpdateDescriptorSets(device, UInt32($0.count), $0.baseAddress, 0, nil) }
        }

        let cb = try beginIfNeeded()
        // Each kernel sees the previous one's writes (and the host's).
        barrier(cb, dst: VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
                dstAccess: VkAccessFlagBits(VK_ACCESS_SHADER_READ_BIT.rawValue | VK_ACCESS_SHADER_WRITE_BIT.rawValue))
        vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_COMPUTE, p.pipeline)
        var setRef: VkDescriptorSet? = set
        vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_COMPUTE, p.layout, 0, 1, &setRef, 0, nil)
        let g = GPUKernel.groupSize
        vkCmdDispatch(cb, UInt32((width + g - 1) / g), UInt32((height + g - 1) / g), 1)
        dispatchesInBatch += 1
    }

    public func flush() throws {
        guard let cb = commandBuffer else { return }
        commandBuffer = nil
        barrier(cb, dst: VK_PIPELINE_STAGE_HOST_BIT, dstAccess: VK_ACCESS_HOST_READ_BIT)
        vkEndCommandBuffer(cb)
        var cbRef: VkCommandBuffer? = cb
        let src = withUnsafePointer(to: &cbRef) { cbp -> VkResult in
            var submit = VkSubmitInfo()
            submit.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO
            submit.commandBufferCount = 1
            submit.pCommandBuffers = cbp
            return vkQueueSubmit(queue, 1, &submit, fence)
        }
        defer {
            vkFreeCommandBuffers(device, commandPool, 1, &cbRef)
            vkResetDescriptorPool(device, descriptorPool, 0)
            inFlight.removeAll()
            dispatchesInBatch = 0
        }
        guard src == VK_SUCCESS else { throw GPUError("vkQueueSubmit failed (\(src.rawValue))") }
        var f: VkFence? = fence
        let wrc = vkWaitForFences(device, 1, &f, VkBool32(VK_TRUE), UInt64.max)
        vkResetFences(device, 1, &f)
        guard wrc == VK_SUCCESS else { throw GPUError("vkWaitForFences failed (\(wrc.rawValue))") }
    }
}
#endif
