import Foundation
import RealityKit
import Combine

@MainActor final class RoomModelCache {
    static let shared = RoomModelCache()
    typealias Completion = (Result<Entity, Error>) -> Void
    typealias Loader = (URL, @escaping Completion) -> AnyCancellable
    typealias Refiner = @MainActor (Entity) async throws -> Entity
    private let loader: Loader
    private let refiner:Refiner
    private let timeout:TimeInterval
    private var cached: [String: Entity] = [:]
    private var order: [String] = []
    private var waiting: [String: [Completion]] = [:]
    private var attempts: [String: UUID] = [:]
    private var jobs: [String: AnyCancellable] = [:]
    private var deadlines: [String: DispatchWorkItem] = [:]
    private var refinements: [String:Task<Void,Never>] = [:]
    private var refinementSources: [String:Entity] = [:]
    init(loader: Loader? = nil,refiner:Refiner? = nil,timeout:TimeInterval = 30) {
        self.refiner=refiner ?? { try await SolidScanRefinementRenderer.prepare($0) }
        self.timeout=timeout
        self.loader = loader ?? { url, completion in
            Entity.loadAsync(contentsOf: url).receive(on: DispatchQueue.main).sink(receiveCompletion: {
                if case .failure(let error) = $0 { completion(.failure(error)) }
            }, receiveValue: { completion(.success($0)) })
        }
    }
    func load(_ url: URL, refineSolid:Bool = false, completion: @escaping Completion) {
        let attributes = try? FileManager.default.attributesOfItem(atPath:url.path)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = url.standardizedFileURL.path + ":\(attributes?[.size] ?? ""):\(modified):\(refineSolid ? "refined-v1":"source")"
        if let entity = cached[key] {
            order.removeAll { $0 == key }; order.append(key)
            completion(.success(entity.clone(recursive:true))); return
        }
        if waiting[key] != nil { waiting[key]?.append(completion); return }
        waiting[key] = [completion]
        let ticket = UUID(); attempts[key] = ticket
        let deadline = DispatchWorkItem { [weak self] in
            if let source=self?.refinementSources[key] {
                self?.finish(key,ticket:ticket,.success(source),cacheResult:false);return
            }
            self?.finish(key,ticket:ticket,.failure(NSError(domain:"HomeScene.Model",code:1,userInfo:[NSLocalizedDescriptionKey:"模型加载超时，请重试"])))
        }
        deadlines[key] = deadline
        DispatchQueue.main.asyncAfter(deadline:.now()+timeout,execute:deadline)
        let job = loader(url) { [weak self] result in
            guard let self,self.attempts[key]==ticket else { return }
            if refineSolid,case .success(let source)=result {
                guard self.refinements[key]==nil else { return }
                self.refinementSources[key]=source
                self.refinements[key]=Task { @MainActor [weak self] in
                    do {
                        guard let self else { return }
                        let display=try await self.refiner(source)
                        guard !Task.isCancelled else { return }
                        self.finish(key,ticket:ticket,.success(display))
                    } catch is CancellationError { }
                    catch { self?.finish(key,ticket:ticket,.success(source),cacheResult:false) }
                }
            } else { self.finish(key,ticket:ticket,result) }
        }
        // Test/custom loaders may finish synchronously.
        if waiting[key] != nil { jobs[key] = job } else { job.cancel() }
    }
    private func finish(_ key: String, ticket: UUID, _ result: Result<Entity, Error>,cacheResult:Bool = true) {
        guard attempts[key] == ticket, let callbacks = waiting.removeValue(forKey:key) else { return }
        attempts.removeValue(forKey:key)
        refinements.removeValue(forKey:key)?.cancel()
        refinementSources.removeValue(forKey:key)
        deadlines.removeValue(forKey:key)?.cancel()
        jobs.removeValue(forKey:key)?.cancel()
        if cacheResult,case .success(let entity) = result {
            cached[key] = entity; order.removeAll { $0 == key }; order.append(key)
            while order.count > 2 { cached.removeValue(forKey:order.removeFirst()) }
        }
        for callback in callbacks {
            callback(result.map { $0.clone(recursive:true) })
        }
    }
}
